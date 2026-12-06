import { parse } from 'acorn';
import type { Plugin } from 'vite';

// @dbml/core ships one prebundled file whose `Parser` statically references the SQL importers
// (MySQL, PostgreSQL, SQL Server, Oracle, Snowflake). Their generated ANTLR code is about 20 MB
// and cannot be tree-shaken, but the preview only parses DBML. This plugin replaces each
// generated parser region with empty classes that keep the same top-level names, so the rest of
// the bundle still initialises. SQL import then stops working, which the extension never uses.
const CORE_ENTRY = /@dbml[\\/]core[\\/]lib[\\/]index\.mjs$/;
const REGION_START = '//#region ';
const SLIMMED_REGION = /^src\/parse\/ANTLR\/parsers\//;

function topLevelNames(source: string): string[] {
	const program = parse(source, { ecmaVersion: 'latest', sourceType: 'module' });
	const names: string[] = [];
	for (const statement of program.body) {
		if (statement.type === 'VariableDeclaration') {
			for (const declaration of statement.declarations) {
				if (declaration.id.type !== 'Identifier') {
					throw new Error('slim-dbml-core: unsupported destructuring declaration');
				}
				names.push(declaration.id.name);
			}
		} else if (statement.type === 'FunctionDeclaration' || statement.type === 'ClassDeclaration') {
			if (statement.id) names.push(statement.id.name);
		} else if (statement.type !== 'EmptyStatement' && statement.type !== 'ExpressionStatement') {
			throw new Error(`slim-dbml-core: unsupported statement ${statement.type}`);
		}
	}
	return names;
}

export function slimDbmlCore(): Plugin {
	return {
		name: 'slim-dbml-core',
		enforce: 'pre',
		transform(code, id) {
			if (!CORE_ENTRY.test(id)) return null;

			const [head, ...regions] = code.split(REGION_START);
			let slimmed = 0;
			const rebuilt = regions.map((region) => {
				const newline = region.indexOf('\n');
				const name = region.slice(0, newline);
				if (!SLIMMED_REGION.test(name)) return REGION_START + region;

				const end = region.lastIndexOf('//#endregion');
				const body = region.slice(newline + 1, end === -1 ? undefined : end);
				const names = topLevelNames(body);
				slimmed++;
				const stub = names.length > 0 ? `var ${names.map((n) => `${n} = class {}`).join(', ')};` : '';
				return `${REGION_START}${name}\n${stub}\n//#endregion\n`;
			});

			if (slimmed === 0) {
				throw new Error('slim-dbml-core: no parser regions found; @dbml/core layout changed');
			}
			return { code: head + rebuilt.join(''), map: null };
		}
	};
}
