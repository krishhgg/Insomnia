# Menu bar verification map

[Run the skill](../SKILL.md) once for all three journeys. Read the named cases in
[InsomniaTests](../../../../Tests/InsomniaTests) alongside the transcript. Only
the Minimal test follows one session through all three actions. The other cases
start with their own fixtures.

| Journey | User actions | What to check |
| --- | --- | --- |
| [Start](start.md) | Enter a duration or use a preset | Confirmation, refusal and retry |
| [Extend](extend.md) | Add time during a session | The saved deadline, including a refused extension |
| [End and recover](end.md) | Hold, choose End session or wait | Event routing, restoration, warnings and retained work |

Keep separate results for each entry point, layer and macOS build. The steps
under "How to get to it" describe the live UI. The XCTest sections say which
parts run in process. A missing prerequisite leaves that path unverified.

Krish Garg's earlier VM workflow at `edc8bcf` inspired the action and state
checks. Its macOS 27.0.1 results apply only to app source `b8e7e20`. A hold
there opened the extension pills. Since then the status view has changed how
it handles relayed clicks. Recheck that exact gesture on the target build.
