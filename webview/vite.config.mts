import { fileURLToPath } from 'node:url';
import { svelte } from '@sveltejs/vite-plugin-svelte';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'vite';

import { slimDbmlCore } from './plugins/slim-dbml-core.mts';

const root = fileURLToPath(new URL('.', import.meta.url));

export default defineConfig({
	root,
	plugins: [slimDbmlCore(), tailwindcss(), svelte()],
	build: {
		outDir: fileURLToPath(new URL('../media', import.meta.url)),
		emptyOutDir: true,
		cssCodeSplit: false,
		sourcemap: false,
		rolldownOptions: {
			input: fileURLToPath(new URL('./src/main.ts', import.meta.url)),
			output: {
				entryFileNames: 'webview.js',
				assetFileNames: 'webview.[ext]'
			}
		}
	}
});
