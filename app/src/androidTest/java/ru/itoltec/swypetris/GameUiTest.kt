package ru.itoltec.swypetris

import android.app.Application
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import androidx.test.espresso.Espresso
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.bottom
import androidx.compose.ui.test.center
import androidx.compose.ui.test.doubleClick
import androidx.compose.ui.test.height
import androidx.compose.ui.test.left
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.right
import androidx.compose.ui.test.swipe
import androidx.compose.ui.test.top
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.lifecycle.ViewModelProvider
import androidx.lifecycle.ViewModelStore
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Проверяет реальные Compose-экраны, касания и сохранение партии в модели Activity. */
@RunWith(AndroidJUnit4::class)
class GameUiTest {
    @get:Rule(order = 0) val storage = IsolatedStorageRule()
    @get:Rule(order = 1) val compose = createAndroidComposeRule<MainActivity>()

    /** Возвращает ту же модель, которой владеет проверяемая Activity. */
    private fun model() = ViewModelProvider(compose.activity)[GameViewModel::class.java]

    // The Activity can be idle before window focus starts the intro clock.
    // Menu actions stay hidden from semantics until the intro actually ends.
    private fun clickInitialMenuAction(tag: String) {
        val current = compose.runOnIdle { model() }
        // Android supplies focus. After the first frame, Compose owns the remaining animation.
        compose.waitUntil(10000) { current.launchIntroMillis > 0L }
        compose.mainClock.advanceTimeUntil(LaunchIntroMotion.DURATION) { !current.launchIntroPending }
        compose.onNodeWithTag(tag).assertIsDisplayed().performClick()
    }

    /** Пересоздание контактов сохраняет экран, портретную ориентацию и приостановленную партию. */
    @Test fun contactsSurviveRecreation() {
        compose.runOnIdle { model().newGame(); model().navigation.contacts() }
        val saved = model().game
        compose.activityRule.scenario.recreate()
        compose.onNodeWithTag("contactsPage").assertIsDisplayed()
        compose.runOnIdle {
            assertEquals(GameScreen.CONTACTS, model().screen)
            assertEquals(saved, model().game)
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT, compose.activity.requestedOrientation)
        }
        Espresso.pressBack()
        compose.runOnIdle {
            assertEquals(GameScreen.MENU, model().screen)
            assertEquals(saved, model().game)
        }
    }

    /** Пересоздание справки сохраняет экран и не возобновляет партию автоматически. */
    @Test fun helpSurvivesRecreation() {
        compose.runOnIdle { model().newGame(); model().navigation.menu() }
        compose.onNodeWithTag("help").performClick()
        val saved = model().game
        compose.activityRule.scenario.recreate()
        compose.onNodeWithTag("helpPage").assertIsDisplayed()
        compose.runOnIdle {
            assertEquals(GameScreen.HELP, model().screen)
            assertEquals(saved, model().game)
        }
        compose.onNodeWithTag("helpBack").assertDoesNotExist()
        Espresso.pressBack()
        compose.runOnIdle { assertEquals(GameScreen.MENU, model().screen) }
    }
    /** Настройки доступны из меню; независимые переключатели сохраняются и не возобновляют игру. */
    @Test fun settingsPersistAndReturnToMenu() {
        var oldSound = true
        var oldVibration = true
        var oldHints = false
        compose.runOnIdle {
            oldSound = model().soundEnabled
            oldVibration = model().vibrationEnabled
            oldHints = model().hintsEnabled
        }
        try {
            clickInitialMenuAction("settings")
            compose.onNodeWithTag("sound").performScrollTo().performClick()
            compose.onNodeWithTag("vibration").performScrollTo().performClick()
            compose.onNodeWithTag("hints").performScrollTo().performClick()
            compose.runOnIdle {
                val store = ViewModelStore()
                try {
                    val factory = ViewModelProvider
                        .AndroidViewModelFactory(ApplicationProvider.getApplicationContext<Application>())
                    val fresh = ViewModelProvider(store, factory)[GameViewModel::class.java]
                    assertEquals(!oldSound, fresh.soundEnabled)
                    assertEquals(!oldVibration, fresh.vibrationEnabled)
                    assertEquals(!oldHints, fresh.hintsEnabled)
                    assertEquals(GameScreen.SETTINGS, model().screen)
                } finally { store.clear() }
            }
            compose.onNodeWithText("Назад").assertDoesNotExist()
            Espresso.pressBack()
            compose.onNodeWithContentDescription("SWYPETRIS").assertIsDisplayed()
            compose.onNodeWithTag("sound").assertDoesNotExist()
        } finally {
            compose.runOnIdle {
                model().options.setSound(oldSound)
                model().options.setVibration(oldVibration)
                model().options.setHints(oldHints)
            }
        }
    }

    @Test fun settingsRowsRespondToWholeTarget() {
        clickInitialMenuAction("settings")
        var originalHints = false
        compose.runOnIdle {
            originalHints = model().hintsEnabled
        }
        try {
            compose.onNodeWithTag("hintsRow").performScrollTo().performClick()
            compose.onNodeWithTag("difficulty_hard").assertDoesNotExist()
            compose.runOnIdle {
                assertEquals(!originalHints, model().hintsEnabled)
            }
            compose.onNodeWithTag("settingsBack").performScrollTo().performClick()
            compose.runOnIdle { assertEquals(GameScreen.MENU, model().screen) }
        } finally {
            compose.runOnIdle {
                model().options.setHints(originalHints)
            }
        }
    }

    /** Two taps step down without rotating; Back opens the ordinary menu. */
    @Test fun twoTapsStepDownAndBackPreservesGame() {
        clickInitialMenuAction("newGame")
        var rotation = -1
        var y = 0
        compose.runOnIdle {
            rotation = model().game!!.active.rotation
            y = model().game!!.active.y
        }
        compose.onNodeWithTag("gameArea").performTouchInput { doubleClick(center) }
        compose.runOnIdle {
            assertEquals(rotation, model().game!!.active.rotation)
            assertTrue(model().game!!.active.y >= y + 2)
            assertEquals(GameScreen.PLAYING, model().screen)
        }
        Espresso.pressBack()
        compose.onNodeWithContentDescription("SWYPETRIS").assertIsDisplayed()
        var saved: GameState? = null
        compose.runOnIdle { saved = model().game }
        // Check the button's result in the same UI event, before the real game timer can tick.
        compose.onNodeWithText("Продолжить").performSemanticsAction(SemanticsActions.OnClick) { resume ->
            assertTrue(resume())
            assertEquals(GameScreen.PLAYING, model().screen)
            assertEquals(saved, model().game)
        }
        compose.onNodeWithTag("board").assertIsDisplayed()
    }

    /** Короткий свайп вниз фиксирует фигуру, перезапуск обнуляет поле и очки. */
    @Test fun dropRestartAndMenuNavigation() {
        clickInitialMenuAction("newGame")
        compose.onNodeWithTag("score").assertTextEquals("0")
        val density = compose.activity.resources.displayMetrics.density
        val slop = android.view.ViewConfiguration.get(compose.activity).scaledTouchSlop / density
        val distance = (maxOf(GestureConfig().dropDistance, slop * 4) + 4) * density
        compose.onNodeWithTag("gameArea").performTouchInput {
            swipe(center, center + Offset(0f, distance), 100)
        }
        var score = 0L
        compose.runOnIdle {
            assertEquals(1, model().game!!.generation)
            assertTrue(model().game!!.score > 0)
            score = model().game!!.score
        }
        compose.onNodeWithTag("score").assertTextEquals("$score")
        compose.runOnIdle {
            model().pause()
        }
        compose.onNodeWithText("Новая игра").performClick()
        compose.runOnIdle {
            assertEquals(0L, model().game!!.score)
            assertEquals(0, model().game!!.generation)
            model().pause()
        }
        compose.onNodeWithTag("mainMenu").assertIsDisplayed()
        compose.onNodeWithContentDescription("SWYPETRIS").assertIsDisplayed()
        compose.onNodeWithText("Продолжить").performClick()
        compose.onNodeWithTag("board").assertIsDisplayed()
    }

    /** Пересоздание Activity сохраняет поле и ставит игру на паузу. */
    @Test fun activityRecreationKeepsGamePaused() {
        clickInitialMenuAction("newGame")
        var previous: GameState? = null
        compose.runOnIdle {
            model().input.command(GameCommand.HARD_DROP)
            model().pause()
            previous = model().game
        }
        compose.activityRule.scenario.recreate()
        compose.onNodeWithTag("mainMenu").assertIsDisplayed()
        compose.onNodeWithTag("resumeGame").assertIsDisplayed()
        compose.runOnIdle { assertEquals(previous, model().game) }
    }

    /** Рекорд доступен новой модели, а игровые команды во время паузы игнорируются. */
    @Test fun recordPersistsAndPauseIgnoresCommands() {
        compose.runOnIdle {
            val current = model()
            current.newGame()
            current.input.command(GameCommand.HARD_DROP)
            val originalHints = current.hintsEnabled
            current.options.setHints(!originalHints)
            val store = ViewModelStore()
            try {
                val factory = ViewModelProvider
                    .AndroidViewModelFactory(ApplicationProvider.getApplicationContext<Application>())
                val fresh = ViewModelProvider(store, factory)[GameViewModel::class.java]
                assertEquals(current.record, fresh.record)
                assertEquals(!originalHints, fresh.hintsEnabled)
            } finally {
                current.options.setHints(originalHints)
                store.clear()
            }
            current.pause()
            val paused = current.game
            current.input.command(GameCommand.TICK)
            assertEquals(paused, current.game)
        }
    }

    /** Поле, сетка и жесты используют одну область ниже строки состояния. */
    @Test fun boardFillsPortraitWindowUnderNavigation() {
        clickInitialMenuAction("newGame")
        compose.runOnIdle {
            assertEquals(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT, compose.activity.requestedOrientation)
            assertEquals(Configuration.ORIENTATION_PORTRAIT, compose.activity.resources.configuration.orientation)
        }
        compose.waitUntil(5000) {
            androidx.core.view.ViewCompat.getRootWindowInsets(compose.activity.window.decorView)
                ?.isVisible(androidx.core.view.WindowInsetsCompat.Type.statusBars()) == true
        }
        compose.runOnIdle { assertEquals(GameScreen.PLAYING, model().screen) }
        val board = compose.onNodeWithTag("board").fetchSemanticsNode().boundsInRoot
        val area = compose.onNodeWithTag("gameArea").fetchSemanticsNode().boundsInRoot
        val grid = compose.onNodeWithTag("gridBackground").fetchSemanticsNode().boundsInRoot
        val preview = compose.onNodeWithTag("nextPreview").fetchSemanticsNode().boundsInRoot
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        assertEquals(board, grid)
        val insets = androidx.core.view.ViewCompat.getRootWindowInsets(compose.activity.window.decorView)!!
            .getInsets(androidx.core.view.WindowInsetsCompat.Type.systemBars() or
                androidx.core.view.WindowInsetsCompat.Type.displayCutout())
        assertEquals(root.top, board.top, 1f)
        assertEquals(root.top + insets.top, area.top, 1f)
        assertEquals(board.left, area.left, 1f)
        assertEquals(board.right, area.right, 1f)
        assertEquals(board.bottom, area.bottom, 1f)
        val cutout = androidx.core.view.ViewCompat.getRootWindowInsets(compose.activity.window.decorView)!!
            .getInsets(androidx.core.view.WindowInsetsCompat.Type.displayCutout())
        assertEquals(root.left + cutout.left, board.left, 1f)
        assertEquals(root.right - cutout.right, board.right, 1f)
        assertEquals(root.bottom, board.bottom, 1f)
        val cellHeight = area.height / (BoardGeometry.VISIBLE_ROWS + SPAWN_DISPLAY_ROWS - 1)
        assertEquals(board.left, preview.left, 1f)
        assertEquals(board.right, preview.right, 1f)
        assertEquals(area.top, preview.top, 1f)
        assertEquals(area.top + cellHeight * 2, preview.bottom, 1f)
        compose.onNodeWithTag("score").assertIsDisplayed()
        Espresso.pressBack()
        compose.onNodeWithTag("mainMenu").assertIsDisplayed()
        compose.waitUntil(5000) {
            androidx.core.view.ViewCompat.getRootWindowInsets(compose.activity.window.decorView)
                ?.isVisible(androidx.core.view.WindowInsetsCompat.Type.statusBars()) == true
        }
    }
}
