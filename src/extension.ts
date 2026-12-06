import { randomBytes } from 'node:crypto';

import * as vscode from 'vscode';

import { diffText } from './text-diff';

type Locale = 'ja' | 'en' | 'es';

const DBML_LANGUAGE_ID = 'dbml';
const panels = new Map<string, vscode.WebviewPanel>();

export function activate(context: vscode.ExtensionContext) {
	context.subscriptions.push(
		vscode.commands.registerCommand('schemata.openPreview', () => openPreview(context))
	);
}

export function deactivate() {
	for (const panel of panels.values()) panel.dispose();
	panels.clear();
}

function resolveLocale(language: string): Locale {
	const base = language.toLowerCase().split('-')[0];
	return base === 'ja' || base === 'es' ? base : 'en';
}

function isDbml(document: vscode.TextDocument): boolean {
	return (
		document.languageId === DBML_LANGUAGE_ID || document.fileName.toLowerCase().endsWith('.dbml')
	);
}

function openPreview(context: vscode.ExtensionContext) {
	const document = vscode.window.activeTextEditor?.document;
	if (!document || !isDbml(document)) {
		void vscode.window.showWarningMessage('DBML ファイルを開いてからプレビューを実行してください。');
		return;
	}

	const key = document.uri.toString();
	const existing = panels.get(key);
	if (existing) {
		existing.reveal(vscode.ViewColumn.Beside, true);
		return;
	}

	const mediaRoot = vscode.Uri.joinPath(context.extensionUri, 'media');
	const panel = vscode.window.createWebviewPanel(
		'schemata.preview',
		`Schemata: ${basename(document.fileName)}`,
		{ viewColumn: vscode.ViewColumn.Beside, preserveFocus: true },
		{
			enableScripts: true,
			retainContextWhenHidden: true,
			localResourceRoots: [mediaRoot]
		}
	);
	panels.set(key, panel);
	panel.webview.html = renderHtml(panel.webview, mediaRoot);

	const locale = resolveLocale(vscode.env.language);
	const post = () => panel.webview.postMessage({ type: 'update', dbml: document.getText(), locale });

	const changeSubscription = vscode.workspace.onDidChangeTextDocument((event) => {
		if (event.document.uri.toString() === key) void post();
	});
	const closeSubscription = vscode.workspace.onDidCloseTextDocument((closed) => {
		if (closed.uri.toString() === key) panel.dispose();
	});

	panel.webview.onDidReceiveMessage(async (message: unknown) => {
		if (!isRecord(message)) return;
		if (message.type === 'ready') {
			void post();
		} else if (message.type === 'edit' && typeof message.dbml === 'string') {
			await applyEdit(document, message.dbml);
		}
	});

	panel.onDidDispose(() => {
		panels.delete(key);
		changeSubscription.dispose();
		closeSubscription.dispose();
	});
}

async function applyEdit(document: vscode.TextDocument, next: string) {
	const change = diffText(document.getText(), next);
	if (!change) return;

	const edit = new vscode.WorkspaceEdit();
	edit.replace(
		document.uri,
		new vscode.Range(document.positionAt(change.start), document.positionAt(change.end)),
		change.replacement
	);
	if (!(await vscode.workspace.applyEdit(edit))) {
		void vscode.window.showErrorMessage('DBML ファイルへの変更を適用できませんでした。');
	}
}

function renderHtml(webview: vscode.Webview, mediaRoot: vscode.Uri): string {
	const nonce = randomBytes(16).toString('base64');
	const script = webview.asWebviewUri(vscode.Uri.joinPath(mediaRoot, 'webview.js'));
	const style = webview.asWebviewUri(vscode.Uri.joinPath(mediaRoot, 'webview.css'));
	// The diagram styles SVG through inline style attributes, so style-src needs 'unsafe-inline'.
	const csp = [
		"default-src 'none'",
		`style-src ${webview.cspSource} 'unsafe-inline'`,
		`script-src 'nonce-${nonce}'`,
		`font-src ${webview.cspSource}`,
		`img-src ${webview.cspSource} data:`
	].join('; ');

	return `<!doctype html>
<html lang="en">
<head>
<meta charset="UTF-8" />
<meta http-equiv="Content-Security-Policy" content="${csp}" />
<meta name="viewport" content="width=device-width, initial-scale=1.0" />
<link rel="stylesheet" href="${style}" />
<title>Schemata</title>
</head>
<body>
<div id="app"></div>
<script type="module" nonce="${nonce}" src="${script}"></script>
</body>
</html>`;
}

function basename(fileName: string): string {
	return fileName.split(/[\\/]/).pop() ?? fileName;
}

function isRecord(value: unknown): value is Record<string, unknown> {
	return typeof value === 'object' && value !== null;
}
