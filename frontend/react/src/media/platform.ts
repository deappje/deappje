import { createContext, useContext } from "react";
import { canvasRaster, type Raster } from "./image";

// What only the platform does, where a test stands in for it: decoding a
// picked image (jsdom has no canvas) and handing a file to the person
// (jsdom does not download).

/** How this platform decodes and draws a picked image: the canvas, unless a test says otherwise. */
export const RasterContext = createContext<Raster>(canvasRaster);

export function useRaster(): Raster {
  return useContext(RasterContext);
}

/** A file handed to the person: its name, its type and its bytes, or its text. */
export interface Download {
  name: string;
  type: string;
  content: Uint8Array | string;
}

/** The browser's download: a link to a Blob, followed and let go of. */
export function browserDownload({ name, type, content }: Download): void {
  const url = URL.createObjectURL(new Blob([content as Uint8Array<ArrayBuffer> | string], { type }));
  const link = document.createElement("a");
  link.href = url;
  link.download = name;
  document.body.append(link);
  link.click();
  link.remove();
  // The browser has taken the Blob by the time the click returns; the URL is held a little longer for the ones that have not.
  setTimeout(() => URL.revokeObjectURL(url), 60_000);
}

/** How this platform hands a file to the person: a download, unless a test says otherwise. */
export const DownloadContext = createContext<(file: Download) => void>(browserDownload);

export function useDownload(): (file: Download) => void {
  return useContext(DownloadContext);
}
