// One name for the extension API in every browser: Firefox and Safari have `browser` (with
// promises), Chrome has `chrome` (promises too in Manifest V3 when no callback is passed).
globalThis.ext = globalThis.browser ?? globalThis.chrome;
