--------------------------- MODULE SleepRecovery ---------------------------
\* Run .github/scripts/check-sleep-recovery.sh. For the Swift test and
\* coverage see .cursor/skills/verify-sleep-recovery/SKILL.md.
\*
\* One start, just after SessionManager.performStart has written both files,
\* armed the agent and launched the disable command under the recovery lock.
\* The app can crash before the command runs, after it applies, or after exit.
CONSTANT ChildKeepsLock
VARIABLES appAlive, command, expired, agent, disabled, journaled

vars == <<appAlive, command, expired, agent, disabled, journaled>>

Init ==
    /\ appAlive = TRUE
    /\ command = "pending"
    /\ expired = FALSE
    /\ agent = "waiting"
    /\ disabled = FALSE
    /\ journaled = TRUE

AppCrashes ==
    /\ appAlive
    /\ appAlive' = FALSE
    /\ UNCHANGED <<command, expired, agent, disabled, journaled>>

DeadlinePasses ==
    /\ ~expired
    /\ expired' = TRUE
    /\ UNCHANGED <<appAlive, command, agent, disabled, journaled>>

DisableSleep ==
    /\ command = "pending"
    /\ command' = "applied"
    /\ disabled' = TRUE
    /\ UNCHANGED <<appAlive, expired, agent, journaled>>

\* A failed command can exit before changing anything. Even a command
\* that applied the setting can time out or return an error.
CommandExits ==
    /\ command \in {"pending", "applied"}
    /\ command' = "exited"
    /\ UNCHANGED <<appAlive, expired, agent, disabled, journaled>>

\* AppCrashes closes the app's descriptor, as RecoveryLockHandle.release
\* does in testPendingDisableKeepsTheLockThroughACrash. CancellableCommand
\* gives the child a duplicate as stdin. Only model backstop.sh polls
\* that find an expired session after the crash.
BackstopTakesLock ==
    /\ agent = "waiting"
    /\ expired /\ ~appAlive
    /\ ~ChildKeepsLock \/ command = "exited"
    /\ agent' = "locked"
    /\ UNCHANGED <<appAlive, command, expired, disabled, journaled>>

\* backstop.sh runs disablesleep 0 for the journaled change. Applying
\* the setting, observing a successful exit and publishing the cleared
\* journal are separate steps. Only publication removes the claim.
RestoreSleep ==
    /\ agent = "locked"
    /\ agent' = "restored"
    /\ disabled' = FALSE
    /\ UNCHANGED <<appAlive, command, expired, journaled>>

RestoreExitsZero ==
    /\ agent = "restored"
    /\ agent' = "confirmed"
    /\ UNCHANGED <<appAlive, command, expired, disabled, journaled>>

ClearJournal ==
    /\ agent = "confirmed"
    /\ agent' = "done"
    /\ journaled' = FALSE
    /\ UNCHANGED <<appAlive, command, expired, disabled>>

\* Failure before or after the effect, or failure to publish. A new
\* poll can take the lock only once the old attempt's holders have exited.
RetryLater ==
    /\ agent' = "waiting"
    /\ UNCHANGED <<appAlive, command, expired, disabled, journaled>>

RestoreFailed == agent = "locked" /\ RetryLater
RestoreUnconfirmed == agent = "restored" /\ RetryLater
PublishFailed == agent = "confirmed" /\ RetryLater

\* Only the finished run can stop here without a TLC deadlock error.
Done == agent = "done" /\ command = "exited" /\ UNCHANGED vars

Next == AppCrashes \/ DeadlinePasses \/ DisableSleep \/ CommandExits
        \/ BackstopTakesLock \/ RestoreSleep \/ RestoreExitsZero
        \/ ClearJournal \/ RestoreFailed \/ RestoreUnconfirmed
        \/ PublishFailed \/ Done

SleepHasOwner == disabled => journaled
=============================================================================
