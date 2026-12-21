// Banksy Wallet: do not run inside another site's frame (clickjacking guard).
// The frame-ancestors header in _headers does this where the host can send
// headers; this file covers hosts that cannot, such as GitHub Pages.
if (window.top !== window.self) {
  document.documentElement.style.display = 'none';
}
