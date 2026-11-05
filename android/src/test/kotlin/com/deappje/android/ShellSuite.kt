package com.deappje.android

import org.junit.runner.RunWith
import org.junit.runners.Suite

/**
 * The blocks that drive the shell's own code: the wake-up dispatcher (F50)
 * and the screens' state holder (F60 and up).
 */
@RunWith(Suite::class)
@Suite.SuiteClasses(WakeUpsFeatureTest::class, ScreensFeatureTest::class)
class ShellFeatureSuite
