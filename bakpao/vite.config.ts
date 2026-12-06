import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { VitePWA } from 'vite-plugin-pwa';

export default defineConfig({
  plugins: [
    react(),
    VitePWA({
      registerType: 'autoUpdate',
      includeAssets: ['icon.svg'],
      manifest: {
        name: 'Bakpao Kasir',
        short_name: 'Bakpao',
        description: 'Kasir, pesanan, produksi dan stok usaha bakpao',
        lang: 'id',
        start_url: '/',
        display: 'standalone',
        background_color: '#f4efe6',
        theme_color: '#c8102e',
        icons: [
          { src: 'icon.svg', sizes: 'any', type: 'image/svg+xml', purpose: 'any' },
          { src: 'icon.svg', sizes: 'any', type: 'image/svg+xml', purpose: 'maskable' }
        ]
      },
      workbox: { globPatterns: ['**/*.{js,css,html,svg,woff2}'], navigateFallback: '/index.html' }
    })
  ],
  test: { environment: 'node' }
} as never);
