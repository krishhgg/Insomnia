#!/bin/bash
# Run the mapped AppKit cases serially. Nothing here launches Insomnia.app.
set -euo pipefail
cd "$(dirname "$0")/../../../.."

doctor() {
    git rev-parse HEAD
    git --no-optional-locks status --short
    sw_vers
    xcodebuild -version
    swift --version
    if [[ ! -f Package.swift || ! -d Tests/InsomniaTestHome ]] ||
       (( $(sw_vers -productVersion | cut -d. -f1) < 26 )) ||
       ! launchctl print "gui/$(id -u)" >/dev/null; then
        echo "Need an Insomnia checkout and a macOS 26+ GUI login." >&2
        exit 1
    fi
    echo "Ready to build the in-process tests."
}

case "${1-}" in
    doctor) doctor; exit ;;
    run) ;;
    *) echo "usage: $0 doctor|run" >&2; exit 2 ;;
esac

# SwiftPM can exit zero even if a filter matched nothing. Require a pass
# for each named XCTest, including the isolation checks.
cases=(
    TestIsolationTests/testLoaderCreatedItsHomeOutsideTheRealLibrary
    TestIsolationTests/testEveryResolvedPathSitsInsideTheTestHome
    TestIsolationTests/testDefaultLogLineStaysOutOfTheRealLog
    TestIsolationTests/testTempHomeDestroyKeepsTheProcessWideHome
    MenuClickEventTests/testMinimalClicksStartAndExtendThenAHoldRestoresSleep
    MenuClickEventTests/testRightClickAndControlClickOnlyOpenTheMenu
    MenuClickEventTests/testInPopoverStyleARightClickGoesOnToTheButton
    OneClickStartTests/testTheSwitchDecidesWhetherAClickStartsTheDefaultLength
    OneClickStartTests/testOptionClickOpensTheControlsWithTheSwitchOn
    OneClickStartTests/testRightClickAndControlClickOpenThePopoverWithTheSwitchOn
    OneClickStartTests/testARefusedClickShowsWhyWithoutAnotherClick
    OneClickStartTests/testAClickDuringASessionNeverEndsItWithTheSwitchOn
    MinimalModeTests/testRefusedStartStaysIconOnlyReportsTheErrorAndAllowsRetry
    MinimalModeTests/testRefusedExtensionKeepsTheSessionAndSurfacesItsErrorInTheExistingMenu
    ReconcileTests/testStartFailsBeforeDisablingSleepWhenBackstopCannotBeArmed
    ReconcileTests/testExtendKeepsOldDeadlineWhenBackstopCannotBeConfirmed
    CompactInputTests/testCompactAndInlinePillsApplyTheSameEditingSequence
    CompactModeTests/testInlineStartCanConfirmAfterSwitchingToCompactWithoutStartingTwice
    CompactModeTests/testCompactSubmitWaitsForConfirmationAndIgnoresRepeatSubmit
    CompactModeTests/testCompactExtensionReturnsToCountdownOnlyAfterConfirmation
    CompactModeTests/testCompactRefusedExtensionPreservesLiveSessionAndShowsTheError
    CompactModeTests/testCompactEndWaitsForTheManagerAndReturnsToAnIdleEye
    PopoverStyleTests/testAPendingPopoverStartCarriesOverToTheNewStyle
    PopoverStyleTests/testAnExtendChipRefusedAfterSwitchingToCompactRetriesTheChipsDuration
    PopoverStyleTests/testTheRingEndsTheSessionOnlyWhileThePopoverIsUp
    HoldToEndEventTests/testHoldingTheCrossEndsTheSessionWhateverTheSystemReports
    HoldToEndEventTests/testAShortPressOnTheCrossDoesNothingAndDoesNotOpenThePills
    HoldToEndEventTests/testSlidingOffTheCrossWhileHoldingCancelsTheHold
    HoldToEndEventTests/testTheCountdownAndTheEyeStillTakeTheirOwnClicks
    HoldToEndEventTests/testOnMacOS26AClickAtTheMiddleIsNotMovedToWhereThePointerIs
    HoldToEndEventTests/testTheNativeRingInTheCompactPanelChecksTheButtonAndThePointerToo
    MenuBarCountdownOptionTests/testTheTimeLeftHeadsTheMenuAndEndSessionSitsAboveSettings
    MenuBarCountdownOptionTests/testTheMenuCarriesTheTimeLeftOnlyWhileASessionRunsWithTheCountdownOff
    MenuBarCountdownOptionTests/testTheMenuCarriesTheTimeLeftInTheStylesWithNoCountdownInTheBar
    EndSessionMenuTests/testIdleAndPendingStartHaveNoEndMenuItem
    EndSessionMenuTests/testMenuClickEndsAndRestoresTheSessionWithoutQuitting
    EndSessionMenuTests/testMenuEndWhileExtensionWaitsLeavesNoSessionOrExtensionUI
    EndSessionMenuTests/testFailedMenuRestorationRetainsJournalAndShowsTheError
    DeadlineTimerTests/testTheTimerEndsTheSessionWhenTheClockAgreesWithIt
)

umask 077
mkdir -p .build
out=$(mktemp -d "$PWD/.build/verify-insomnia.XXXXXXXX")
echo "Evidence: $out"
doctor 2>&1 | tee "$out/doctor.log"
printf '%s\n' "${cases[@]}" > "$out/cases.txt"
filters=()
for name in "${cases[@]}"; do
    filters+=(--filter "^InsomniaTests\\.$name$")
done

NSUnbufferedIO=YES swift test -j 2 --no-parallel --disable-swift-testing "${filters[@]}" 2>&1 | tee "$out/tests.log"
for name in "${cases[@]}"; do
    if ! grep -Fq "Test Case '-[InsomniaTests.${name/\// }]' passed" "$out/tests.log"; then
        echo "Missing XCTest pass for $name" | tee -a "$out/tests.log" >&2
        exit 1
    fi
done
echo "PASS: ${#cases[@]} in-process cases. Live menu bar unverified." | tee "$out/result.txt"
