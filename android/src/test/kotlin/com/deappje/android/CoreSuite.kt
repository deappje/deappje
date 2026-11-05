package com.deappje.android

import org.junit.runner.RunWith
import org.junit.runners.Suite

/**
 * The feature suite's blocks that drive the core through the bindings
 * (docs/01-deappje/03-testing.md, "Feature suites"): session and device
 * (F01-F05), groups and membership (F06-F12), history and the window
 * (F13-F17), conflicts (F40-F43). The object types (F20-F35) are a target
 * of their own, `ObjectsFeatureTest`.
 */
@RunWith(Suite::class)
@Suite.SuiteClasses(SessionFeatureTest::class, GroupsFeatureTest::class, HistoryFeatureTest::class, ConflictsFeatureTest::class)
class CoreFeatureSuite
