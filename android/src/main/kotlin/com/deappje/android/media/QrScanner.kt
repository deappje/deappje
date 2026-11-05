package com.deappje.android.media

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.util.Size
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.viewinterop.AndroidView
import com.deappje.android.model.readQr

/**
 * The camera looking for a QR code: what the lens sees on the screen, and
 * every frame's brightness handed to the model's reader (ZXing, on this
 * phone: no service of anyone's sees a frame). [onCode] gets the first
 * code read, once. The caller holds the camera permission before this is
 * drawn.
 */
@Composable
fun QrScanner(modifier: Modifier = Modifier, onCode: (String) -> Unit, onFailure: (String) -> Unit) {
    val context = LocalContext.current
    val found = rememberUpdatedState(onCode)
    val failed = rememberUpdatedState(onFailure)
    val camera = remember { ScanningCamera(context.applicationContext, { found.value(it) }, { failed.value(it) }) }
    DisposableEffect(camera) { onDispose { camera.close() } }
    AndroidView(
        // The frames are landscape as the sensor gives them; the phone is held upright.
        modifier = modifier.fillMaxWidth(0.7f).aspectRatio(camera.frame.height.toFloat() / camera.frame.width),
        factory = { viewContext ->
            SurfaceView(viewContext).apply {
                holder.setFixedSize(camera.frame.width, camera.frame.height)
                holder.addCallback(object : SurfaceHolder.Callback {
                    override fun surfaceCreated(holder: SurfaceHolder) = camera.open(holder.surface)

                    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {}

                    override fun surfaceDestroyed(holder: SurfaceHolder) = camera.close()
                })
            }
        },
    )
}

/**
 * The back camera through the platform's own camera API, with two
 * outputs: the screen, and a reader whose frames go to the QR reader on a
 * thread of its own.
 */
private class ScanningCamera(context: Context, private val onCode: (String) -> Unit, private val onFailure: (String) -> Unit) {
    private val manager = context.getSystemService(CameraManager::class.java)
    private val main = Handler(context.mainLooper)
    private val thread = HandlerThread("deappje-scanner").apply { start() }
    private val handler = Handler(thread.looper)
    private val cameraId: String? = try {
        manager.cameraIdList.firstOrNull { manager.getCameraCharacteristics(it).get(CameraCharacteristics.LENS_FACING) == CameraCharacteristics.LENS_FACING_BACK }
            ?: manager.cameraIdList.firstOrNull()
    } catch (e: Exception) {
        null
    }

    /** The frame size: the largest the camera gives that is no more than 1280 by 720, enough for a code held up to it. */
    val frame: Size = cameraId?.let { id ->
        manager.getCameraCharacteristics(id).get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
            ?.getOutputSizes(ImageFormat.YUV_420_888)
            ?.filter { it.width <= 1280 && it.height <= 720 }
            ?.maxByOrNull { it.width * it.height }
    } ?: Size(640, 480)

    private var reader: ImageReader? = null
    private var device: CameraDevice? = null
    private var session: CameraCaptureSession? = null

    @Volatile private var done = false

    @SuppressLint("MissingPermission") // The caller asks for the camera before the scanner is drawn.
    fun open(preview: Surface) {
        val id = cameraId ?: return fail("This phone has no camera to scan with.")
        val frames = ImageReader.newInstance(frame.width, frame.height, ImageFormat.YUV_420_888, 2)
        reader = frames
        frames.setOnImageAvailableListener({ source ->
            val image = source.acquireLatestImage() ?: return@setOnImageAvailableListener
            try {
                if (done) return@setOnImageAvailableListener
                // The first plane is the frame's brightness, which is all a QR reader needs; its rows may be padded.
                val plane = image.planes[0]
                val luminance = ByteArray(image.width * image.height)
                val buffer = plane.buffer
                for (row in 0 until image.height) {
                    buffer.position(row * plane.rowStride)
                    buffer.get(luminance, row * image.width, minOf(image.width, buffer.remaining()))
                }
                readQr(luminance, image.width, image.height)?.let { text ->
                    done = true
                    main.post { onCode(text) }
                }
            } catch (e: Exception) {
                Log.w(TAG, "a camera frame could not be read: $e")
            } finally {
                image.close()
            }
        }, handler)
        try {
            manager.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    device = camera
                    start(camera, preview, frames.surface)
                }

                override fun onDisconnected(camera: CameraDevice) = camera.close()

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    fail("The camera did not open (error $error).")
                }
            }, handler)
        } catch (e: Exception) {
            fail("The camera did not open: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    @Suppress("DEPRECATION") // The session by a list of surfaces works on every Android this app runs on (26 and up).
    private fun start(camera: CameraDevice, preview: Surface, frames: Surface) {
        try {
            camera.createCaptureSession(listOf(preview, frames), object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(configured: CameraCaptureSession) {
                    session = configured
                    try {
                        val request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            addTarget(preview)
                            addTarget(frames)
                            set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
                        }
                        configured.setRepeatingRequest(request.build(), null, handler)
                    } catch (e: Exception) {
                        fail("The camera did not start: ${e.message ?: e.javaClass.simpleName}")
                    }
                }

                override fun onConfigureFailed(failed: CameraCaptureSession) = fail("The camera did not start.")
            }, handler)
        } catch (e: Exception) {
            fail("The camera did not start: ${e.message ?: e.javaClass.simpleName}")
        }
    }

    private fun fail(why: String) {
        if (done) return
        done = true
        main.post { onFailure(why) }
    }

    fun close() {
        done = true
        try {
            session?.close()
            device?.close()
            reader?.close()
        } catch (e: Exception) {
            Log.w(TAG, "the camera did not close cleanly: $e")
        }
        session = null
        device = null
        reader = null
        thread.quitSafely()
    }

    private companion object {
        const val TAG = "deappje"
    }
}
