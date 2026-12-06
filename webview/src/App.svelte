<script lang="ts">
	import { onMount } from 'svelte';

	import DbmlDiagram from './lib/DbmlDiagram.svelte';
	import { isLocale, type Locale } from './lib/i18n';

	const vscode = acquireVsCodeApi();

	let dbml = $state('');
	let locale = $state<Locale>('en');
	let darkMode = $state(false);

	function syncTheme() {
		const classes = document.body.classList;
		darkMode = classes.contains('vscode-dark') || classes.contains('vscode-high-contrast');
		document.documentElement.classList.toggle('dark', darkMode);
	}

	onMount(() => {
		syncTheme();
		const observer = new MutationObserver(syncTheme);
		observer.observe(document.body, { attributes: true, attributeFilter: ['class'] });

		const onMessage = (event: MessageEvent) => {
			const message = event.data;
			if (message?.type !== 'update' || typeof message.dbml !== 'string') return;
			dbml = message.dbml;
			if (isLocale(message.locale)) {
				locale = message.locale;
				document.documentElement.lang = message.locale;
			}
		};
		window.addEventListener('message', onMessage);
		vscode.postMessage({ type: 'ready' });

		return () => {
			observer.disconnect();
			window.removeEventListener('message', onMessage);
		};
	});

	function handleChange(updated: string) {
		dbml = updated;
		vscode.postMessage({ type: 'edit', dbml: updated });
	}
</script>

<div class="h-screen w-screen">
	<DbmlDiagram {dbml} {darkMode} {locale} onchange={handleChange} />
</div>
