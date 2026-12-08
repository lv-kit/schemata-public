import { parse } from 'acorn';
import type { Plugin } from 'vite';

// @dbml/core's `Parser` statically references the SQL importers (MySQL, PostgreSQL, SQL Server,
// Oracle, Snowflake). Their generated ANTLR code is about 20 MB and cannot be tree-shaken, but the
// preview only parses DBML. This plugin replaces each generated parser module with an empty class,
// so the rest of the bundle still initialises. SQL import then stops working, which the extension
// never uses.
const PARSER_MODULE = /@dbml[\\/]core[\\/]lib[\\/]parse[\\/]ANTLR[\\/]parsers[\\/].+\.mjs$/;

function exportsOnlyDefault(source: string): boolean {
	const program = parse(source, { ecmaVersion: 'latest', sourceType: 'module' });
	const exported = program.body.flatMap((statement) => {
		if (statement.type === 'ExportDefaultDeclaration') return ['default'];
		if (statement.type === 'ExportAllDeclaration') return ['*'];
		if (statement.type !== 'ExportNamedDeclaration') return [];
		if (statement.declaration) return ['named'];
		return statement.specifiers.map((specifier) =>
			specifier.exported.type === 'Identifier' ? specifier.exported.name : 'named'
		);
	});
	return exported.length === 1 && exported[0] === 'default';
}

export function slimDbmlCore(): Plugin {
	let slimmed = 0;
	return {
		name: 'slim-dbml-core',
		enforce: 'pre',
		buildStart() {
			slimmed = 0;
		},
		transform(code, id) {
			if (!PARSER_MODULE.test(id)) return null;
			if (!exportsOnlyDefault(code)) {
				throw new Error(`slim-dbml-core: unsupported exports in ${id}`);
			}
			slimmed++;
			return { code: 'export default class {}', map: null };
		},
		buildEnd(error) {
			if (!error && slimmed === 0) {
				throw new Error('slim-dbml-core: no parser modules found; @dbml/core layout changed');
			}
		}
	};
}
