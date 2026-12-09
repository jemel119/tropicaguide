# Backend verification

Started: 2026-12-09T23:57:12.855Z

Completed: 2026-12-09T23:58:57.077Z

Environment: Node v24.18.0; win32

Project: demo-tropicaguide

Result: 8/8 suites passed

| Suite | Result | Duration | Log |
|---|---|---|---|
| Profile security rules | PASS | 19.50 s | [Log](01.log) |
| Trip security rules | PASS | 9.21 s | [Log](02.log) |
| Trip creation commands | PASS | 10.85 s | [Log](03.log) |
| Planning consent and travel buffers | PASS | 0.44 s | [Log](04.log) |
| Itinerary transactions | PASS | 15.32 s | [Log](05.log) |
| Packing transactions | PASS | 19.58 s | [Log](06.log) |
| Collaboration transactions | PASS | 20.59 s | [Log](07.log) |
| Inbox notification creation | PASS | 8.68 s | [Log](08.log) |

## Scope and limitations

- Does not verify deployed Cloud Function trigger wiring.
- Does not verify FCM acceptance or phone notification delivery.
- Does not measure two-device synchronization latency.
- Does not verify Storage rules or media uploads.
- Does not replace device, offline, or state-restoration checks.
- Passing suites establish only their implemented assertions.
