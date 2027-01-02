# Video scopes implementation plan

**Goal:** the scopes in `docs/superpowers/specs/2027-01-01-video-scopes-design.md`. **Execution:** native.

- [x] 1. `SOLBELibrary/Scopes/`: `ScopeOptions`, `ScopeFrame`, `ScopeTrace`, `Scopes.trace(_:_:)`, `Scopes.signal`.
      Tests: grey ramp is a diagonal; neutral is centred; red at its target; 2x zoom doubles distance; tonal range
      filter; low pass hides a spike but extents keep it; sRGB and P3 primaries on their triangles; options decode.
- [x] 2. `SOLBEMac/Scopes/`: `ScopeModel` (one measurement at a time, newest wins), `ScopePanel`, `ScopeView`,
      `ScopeOptionsView`; `Workspace.scopes` persisted; pointer position from `CanvasInputView`.
- [x] 3. Japanese text, README, changelog, smoke test with pictures of all five scopes, release build.

**Review focus:** photo switched while measuring; no photo; small window; damaged saved options; both slots equal.
