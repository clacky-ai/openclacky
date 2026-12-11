// ── ModelOAuth · view — render-free feature ───────────────────────────────
//
// ModelOAuth is the network layer for provider subscription login; the settings
// model modal owns the panel (sign-in prompt, device code, account state) and
// calls ModelOAuth.start / poll / probe / logout directly. There is nothing to
// render here. This file exists to satisfy the store/view layering convention.
// ───────────────────────────────────────────────────────────────────────────
