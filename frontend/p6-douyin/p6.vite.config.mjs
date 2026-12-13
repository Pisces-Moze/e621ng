import { defineConfig } from 'vite'
import Vue from '@vitejs/plugin-vue'
import VueJsx from '@vitejs/plugin-vue-jsx'
import VueMacros from 'unplugin-vue-macros/vite'
import { fileURLToPath } from 'node:url'

export default defineConfig({
  plugins: [VueMacros({ plugins: { vue: Vue(), vueJsx: VueJsx() } })],
  resolve: {
    alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) },
    extensions: ['.mjs', '.js', '.ts', '.jsx', '.tsx', '.json', '.vue'],
  },
  publicDir: 'public',
  define: { 'process.env.NODE_ENV': JSON.stringify('production') },
  build: {
    outDir: 'p6-dist',
    lib: { entry: 'src/p6/main.ts', formats: ['es'], fileName: 'feed', cssFileName: 'feed' },
    rollupOptions: { output: { inlineDynamicImports: true } },
  },
})