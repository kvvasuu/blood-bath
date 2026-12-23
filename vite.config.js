import ssl from '@vitejs/plugin-basic-ssl'

export default ({ mode }) => ({
  base: './',   // relative, so the page works under any path on GitHub Pages
  worker: { format: 'es' },
  // `npm run phone`: browsers only allow WebGPU over https, so the page gets a certificate made on the spot.
  plugins: mode === 'phone' ? [ssl()] : [],
})
