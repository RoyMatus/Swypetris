package ru.itoltec.swypetris

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.lifecycle.ViewModelProvider

/** The first idle frame can precede window focus. Menu actions appear only after the intro. */
internal fun AndroidComposeTestRule<*, MainActivity>.clickInitialMenuAction(tag: String) {
    val current = runOnIdle { ViewModelProvider(activity)[GameViewModel::class.java] }
    // Android supplies focus. After the first frame, Compose owns the remaining animation.
    waitUntil(10000) { current.launchIntroMillis > 0L }
    mainClock.advanceTimeUntil(LaunchIntroMotion.DURATION) { !current.launchIntroPending }
    onNodeWithTag(tag).assertIsDisplayed().performClick()
}
