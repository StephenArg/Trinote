// The language of each MIME type Trilium offers for code, loaded the first time it is needed.
// Each entry gives a CodeMirror `Language`, or `null` for the languages that have no grammar, which show plain.

import { Language, LanguageSupport, StreamLanguage } from "@codemirror/language";

const clike = () => import("@codemirror/legacy-modes/mode/clike");
const css = () => import("@codemirror/legacy-modes/mode/css");
const javascript = () => import("@codemirror/lang-javascript");
const ml = () => import("@codemirror/legacy-modes/mode/mllike");
const mscgen = () => import("@codemirror/legacy-modes/mode/mscgen");
const python = () => import("@codemirror/legacy-modes/mode/python");
const sql = () => import("@codemirror/legacy-modes/mode/sql");
const verilog = () => import("@codemirror/legacy-modes/mode/verilog");
const small = () => import("./small-languages.js");

const LOADERS = {
    "application/dart": async () => (await clike()).dart,
    "application/edn": async () => (await import("@codemirror/legacy-modes/mode/clojure")).clojure,
    "application/javascript": async () => (await javascript()).javascript(),
    "application/json": async () => (await import("@codemirror/lang-json")).json(),
    "application/ld+json": async () => (await import("@codemirror/lang-json")).json(),
    "application/mbox": async () => (await import("@codemirror/legacy-modes/mode/mbox")).mbox,
    "application/n-triples": async () => (await import("@codemirror/legacy-modes/mode/ntriples")).ntriples,
    "application/pgp": async () => (await import("@codemirror/legacy-modes/mode/asciiarmor")).asciiArmor,
    "application/sieve": async () => (await import("@codemirror/legacy-modes/mode/sieve")).sieve,
    "application/sparql-query": async () => (await import("@codemirror/legacy-modes/mode/sparql")).sparql,
    "application/typescript": async () => (await javascript()).javascript({ typescript: true }),
    "application/x-bat": async () => (await small()).batch,
    "application/x-cypher-query": async () => (await import("@codemirror/legacy-modes/mode/cypher")).cypher,
    "application/x-powershell": async () => (await import("@codemirror/legacy-modes/mode/powershell")).powerShell,
    "application/xml-dtd": async () => (await import("@codemirror/legacy-modes/mode/dtd")).dtd,
    "application/xquery": async () => (await import("@codemirror/legacy-modes/mode/xquery")).xQuery,
    "message/http": async () => (await import("@codemirror/legacy-modes/mode/http")).http,
    "text/apl": async () => (await import("@codemirror/legacy-modes/mode/apl")).apl,
    "text/coffeescript": async () => (await import("@codemirror/legacy-modes/mode/coffeescript")).coffeeScript,
    "text/css": async () => (await import("@codemirror/lang-css")).css(),
    "text/html": async () => (await import("@codemirror/lang-html")).html(),
    "text/javascript": async () => (await javascript()).javascript(),
    "text/jinja2": async () => (await import("@codemirror/legacy-modes/mode/jinja2")).jinja2,
    "text/jsx": async () => (await javascript()).javascript({ jsx: true }),
    "text/mirc": async () => (await import("@codemirror/legacy-modes/mode/mirc")).mirc,
    "text/tiki": async () => (await import("@codemirror/legacy-modes/mode/tiki")).tiki,
    "text/troff": async () => (await import("@codemirror/legacy-modes/mode/troff")).troff,
    "text/turtle": async () => (await import("@codemirror/legacy-modes/mode/turtle")).turtle,
    "text/typescript-jsx": async () => (await javascript()).javascript({ typescript: true, jsx: true }),
    "text/vbscript": async () => (await import("@codemirror/legacy-modes/mode/vbscript")).vbScript,
    "text/velocity": async () => (await import("@codemirror/legacy-modes/mode/velocity")).velocity,
    "text/x-abap": async () => (await small()).abap,
    "text/x-asterisk": async () => (await import("@codemirror/legacy-modes/mode/asterisk")).asterisk,
    "text/x-brainfuck": async () => (await import("@codemirror/legacy-modes/mode/brainfuck")).brainfuck,
    "text/x-c++src": async () => (await clike()).cpp,
    "text/x-cassandra": async () => (await sql()).cassandra,
    "text/x-clojure": async () => (await import("@codemirror/legacy-modes/mode/clojure")).clojure,
    "text/x-clojurescript": async () => (await import("@codemirror/legacy-modes/mode/clojure")).clojure,
    "text/x-cmake": async () => (await import("@codemirror/legacy-modes/mode/cmake")).cmake,
    "text/x-cobol": async () => (await import("@codemirror/legacy-modes/mode/cobol")).cobol,
    "text/x-common-lisp": async () => (await import("@codemirror/legacy-modes/mode/commonlisp")).commonLisp,
    "text/x-crystal": async () => (await import("@codemirror/legacy-modes/mode/crystal")).crystal,
    "text/x-csharp": async () => (await clike()).csharp,
    "text/x-csrc": async () => (await clike()).c,
    "text/x-cython": async () => (await python()).cython,
    "text/x-d": async () => (await import("@codemirror/legacy-modes/mode/d")).d,
    "text/x-diff": async () => (await import("@codemirror/legacy-modes/mode/diff")).diff,
    "text/x-django": async () => (await import("@codemirror/legacy-modes/mode/jinja2")).jinja2,
    "text/x-dockerfile": async () => (await import("@codemirror/legacy-modes/mode/dockerfile")).dockerFile,
    "text/x-dylan": async () => (await import("@codemirror/legacy-modes/mode/dylan")).dylan,
    "text/x-ebnf": async () => (await import("@codemirror/legacy-modes/mode/ebnf")).ebnf,
    "text/x-ecl": async () => (await import("@codemirror/legacy-modes/mode/ecl")).ecl,
    "text/x-eiffel": async () => (await import("@codemirror/legacy-modes/mode/eiffel")).eiffel,
    "text/x-elixir": async () => (await import("codemirror-lang-elixir")).elixir(),
    "text/x-elm": async () => (await import("@codemirror/legacy-modes/mode/elm")).elm,
    "text/x-erlang": async () => (await import("@codemirror/legacy-modes/mode/erlang")).erlang,
    "text/x-esper": async () => (await sql()).esper,
    "text/x-factor": async () => (await import("@codemirror/legacy-modes/mode/factor")).factor,
    "text/x-fcl": async () => (await import("@codemirror/legacy-modes/mode/fcl")).fcl,
    "text/x-feature": async () => (await import("@codemirror/legacy-modes/mode/gherkin")).gherkin,
    "text/x-forth": async () => (await import("@codemirror/legacy-modes/mode/forth")).forth,
    "text/x-fortran": async () => (await import("@codemirror/legacy-modes/mode/fortran")).fortran,
    "text/x-fsharp": async () => (await ml()).fSharp,
    "text/x-gas": async () => (await import("@codemirror/legacy-modes/mode/gas")).gas,
    "text/x-gdscript": async () => (await small()).gdscript,
    "text/x-gfm": buildMarkdown,
    "text/x-go": async () => (await import("@codemirror/legacy-modes/mode/go")).go,
    "text/x-groovy": async () => (await import("@codemirror/legacy-modes/mode/groovy")).groovy,
    "text/x-gss": async () => (await css()).gss,
    "text/x-haskell": async () => (await import("@codemirror/legacy-modes/mode/haskell")).haskell,
    "text/x-haxe": async () => (await import("@codemirror/legacy-modes/mode/haxe")).haxe,
    "text/x-hcl": async () => (await import("codemirror-lang-hcl")).hcl(),
    "text/x-hxml": async () => (await import("@codemirror/legacy-modes/mode/haxe")).hxml,
    "text/x-idl": async () => (await import("@codemirror/legacy-modes/mode/idl")).idl,
    "text/x-ini": async () => (await small()).ini,
    "text/x-java": async () => (await clike()).java,
    "text/x-julia": async () => (await import("@codemirror/legacy-modes/mode/julia")).julia,
    "text/x-kotlin": async () => (await clike()).kotlin,
    "text/x-latex": async () => (await import("@codemirror/legacy-modes/mode/stex")).stex,
    "text/x-less": async () => (await css()).less,
    "text/x-literate-haskell": async () => (await import("@codemirror/legacy-modes/mode/haskell")).haskell,
    "text/x-livescript": async () => (await import("@codemirror/legacy-modes/mode/livescript")).liveScript,
    "text/x-lua": async () => (await import("@codemirror/legacy-modes/mode/lua")).lua,
    "text/x-mariadb": async () => (await sql()).mariaDB,
    "text/x-markdown": buildMarkdown,
    "text/x-mathematica": async () => (await import("@codemirror/legacy-modes/mode/mathematica")).mathematica,
    "text/x-modelica": async () => (await import("@codemirror/legacy-modes/mode/modelica")).modelica,
    "text/x-mscgen": async () => (await mscgen()).mscgen,
    "text/x-msgenny": async () => (await mscgen()).msgenny,
    "text/x-mssql": async () => (await sql()).msSQL,
    "text/x-mumps": async () => (await import("@codemirror/legacy-modes/mode/mumps")).mumps,
    "text/x-mysql": async () => (await sql()).mySQL,
    "text/x-nginx-conf": async () => (await import("@codemirror/legacy-modes/mode/nginx")).nginx,
    "text/x-nim": async () => (await import("codemirror-lang-nim")).nim(),
    "text/x-nix": async () => (await import("@replit/codemirror-lang-nix")).nix(),
    "text/x-nsis": async () => (await import("@codemirror/legacy-modes/mode/nsis")).nsis,
    "text/x-objectivec": async () => (await clike()).objectiveC,
    "text/x-ocaml": async () => (await ml()).oCaml,
    "text/x-octave": async () => (await import("@codemirror/legacy-modes/mode/octave")).octave,
    "text/x-oz": async () => (await import("@codemirror/legacy-modes/mode/oz")).oz,
    "text/x-pascal": async () => (await import("@codemirror/legacy-modes/mode/pascal")).pascal,
    "text/x-pegjs": async () => (await import("@codemirror/legacy-modes/mode/pegjs")).pegjs,
    "text/x-perl": async () => (await import("@codemirror/legacy-modes/mode/perl")).perl,
    "text/x-pgsql": async () => (await sql()).pgSQL,
    "text/x-php": async () => (await import("@codemirror/lang-php")).php(),
    "text/x-pig": async () => (await import("@codemirror/legacy-modes/mode/pig")).pig,
    "text/x-plsql": async () => (await sql()).plSQL,
    "text/x-properties": async () => (await import("@codemirror/legacy-modes/mode/properties")).properties,
    "text/x-protobuf": async () => (await import("@codemirror/legacy-modes/mode/protobuf")).protobuf,
    "text/x-pug": async () => (await import("@codemirror/legacy-modes/mode/pug")).pug,
    "text/x-puppet": async () => (await import("@codemirror/legacy-modes/mode/puppet")).puppet,
    "text/x-python": async () => (await python()).python,
    "text/x-q": async () => (await import("@codemirror/legacy-modes/mode/q")).q,
    "text/x-regex": async () => (await small()).regex,
    "text/x-rpm-changes": async () => (await import("@codemirror/legacy-modes/mode/rpm")).rpmChanges,
    "text/x-rpm-spec": async () => (await import("@codemirror/legacy-modes/mode/rpm")).rpmSpec,
    "text/x-rsrc": async () => (await import("@codemirror/legacy-modes/mode/r")).r,
    "text/x-ruby": async () => (await import("@codemirror/legacy-modes/mode/ruby")).ruby,
    "text/x-rustsrc": async () => (await import("@codemirror/legacy-modes/mode/rust")).rust,
    "text/x-sas": async () => (await import("@codemirror/legacy-modes/mode/sas")).sas,
    "text/x-sass": async () => (await import("@codemirror/legacy-modes/mode/sass")).sass,
    "text/x-scala": async () => (await clike()).scala,
    "text/x-scheme": async () => (await import("@codemirror/legacy-modes/mode/scheme")).scheme,
    "text/x-scss": async () => (await css()).sCSS,
    "text/x-sh": async () => (await import("@codemirror/legacy-modes/mode/shell")).shell,
    "text/x-smarty": async () => (await import("@ssddanbrown/codemirror-lang-smarty")).smarty,
    "text/x-sml": async () => (await ml()).sml,
    "text/x-solr": async () => (await import("@codemirror/legacy-modes/mode/solr")).solr,
    "text/x-spreadsheet": async () => (await import("@codemirror/legacy-modes/mode/spreadsheet")).spreadsheet,
    "text/x-sql": async () => (await sql()).mySQL,
    "text/x-sqlite": async () => (await sql()).sqlite,
    "text/x-squirrel": async () => (await clike()).squirrel,
    "text/x-stex": async () => (await import("@codemirror/legacy-modes/mode/stex")).stex,
    "text/x-stsrc": async () => (await import("@codemirror/legacy-modes/mode/smalltalk")).smalltalk,
    "text/x-styl": async () => (await import("@codemirror/legacy-modes/mode/stylus")).stylus,
    "text/x-swift": async () => (await import("@codemirror/legacy-modes/mode/swift")).swift,
    "text/x-systemverilog": async () => (await verilog()).verilog,
    "text/x-tcl": async () => (await import("@codemirror/legacy-modes/mode/tcl")).tcl,
    "text/x-textile": async () => (await import("@codemirror/legacy-modes/mode/textile")).textile,
    "text/x-tiddlywiki": async () => (await import("@codemirror/legacy-modes/mode/tiddlywiki")).tiddlyWiki,
    "text/x-toml": async () => (await import("@codemirror/legacy-modes/mode/toml")).toml,
    "text/x-tornado": async () => (await import("@codemirror/legacy-modes/mode/jinja2")).jinja2,
    "text/x-ttcn": async () => (await import("@codemirror/legacy-modes/mode/ttcn")).ttcn,
    "text/x-ttcn-asn": async () => (await import("@codemirror/legacy-modes/mode/asn1")).asn1({}),
    "text/x-ttcn-cfg": async () => (await import("@codemirror/legacy-modes/mode/ttcn-cfg")).ttcnCfg,
    "text/x-twig": async () => (await import("@ssddanbrown/codemirror-lang-twig")).twig(),
    "text/x-vb": async () => (await import("@codemirror/legacy-modes/mode/vb")).vb,
    "text/x-verilog": async () => (await verilog()).verilog,
    "text/x-vhdl": async () => (await import("@codemirror/legacy-modes/mode/vhdl")).vhdl,
    "text/x-vue": async () => (await import("@codemirror/lang-vue")).vue(),
    "text/x-webidl": async () => (await import("@codemirror/legacy-modes/mode/webidl")).webIDL,
    "text/x-xu": async () => (await mscgen()).xu,
    "text/x-yacas": async () => (await import("@codemirror/legacy-modes/mode/yacas")).yacas,
    "text/x-yaml": async () => (await import("@codemirror/legacy-modes/mode/yaml")).yaml,
    "text/x-z80": async () => (await import("@codemirror/legacy-modes/mode/z80")).z80,
    "text/xml": async () => (await import("@codemirror/lang-xml")).xml(),
};

/** Other MIME types, as servers and older notes write them. */
const ALIASES = {
    "application/x-javascript": "text/javascript",
    "application/x-sh": "text/x-sh",
    "application/x-yaml": "text/x-yaml",
    "application/yaml": "text/x-yaml",
    "application/xml": "text/xml",
    "application/toml": "text/x-toml",
    "application/sql": "text/x-sql",
    "image/svg+xml": "text/xml",
    "text/markdown": "text/x-markdown",
    "text/x-dart": "application/dart",
    "text/yaml": "text/x-yaml",
};

/** Names in the fence of a Markdown code block, beside the MIME types' own last part. */
const FENCE_NAMES = {
    bash: "text/x-sh", bat: "application/x-bat", c: "text/x-csrc", cpp: "text/x-c++src", "c++": "text/x-c++src",
    cs: "text/x-csharp", dart: "application/dart", docker: "text/x-dockerfile", golang: "text/x-go",
    htm: "text/html", js: "text/javascript", json: "application/json", jsonc: "application/json", kt: "text/x-kotlin",
    md: "text/x-markdown", "objective-c": "text/x-objectivec", objc: "text/x-objectivec",
    powershell: "application/x-powershell", ps1: "application/x-powershell", py: "text/x-python", r: "text/x-rsrc",
    rb: "text/x-ruby", regexp: "text/x-regex", rs: "text/x-rustsrc", rust: "text/x-rustsrc", shell: "text/x-sh",
    svg: "text/xml", terraform: "text/x-hcl", tex: "text/x-stex", ts: "application/typescript",
    tsx: "text/typescript-jsx", typescript: "application/typescript", vbnet: "text/x-vb", xquery: "application/xquery",
    yml: "text/x-yaml", zsh: "text/x-sh",
};

const loaded = new Map();
const loading = new Map();
const byBlockName = new Map();
for (const mime of [...Object.keys(LOADERS), ...Object.keys(ALIASES)]) byBlockName.set(blockName(mime), mime);
byBlockName.set("application-javascript-env-backend", "text/javascript");
byBlockName.set("application-javascript-env-frontend", "text/javascript");
byBlockName.set("text-x-sqlite-schema-trilium", "text/x-sqlite");

/** `text/x-c++src` as a code block of a text note writes it: `text-x-c-src`. */
export function blockName(mime) {
    return mime.toLowerCase().replace(/[\W_]+/g, "-");
}

/** The MIME type that has a grammar for `name`, a MIME type or a code block's language, or `null`. */
export function resolveMime(name) {
    if (!name) return null;
    const lower = String(name).trim().toLowerCase();
    const plain = lower.split(";")[0].trim();
    const mime = ALIASES[plain] ?? plain;
    if (LOADERS[mime]) return mime;
    const fromBlock = byBlockName.get(lower);
    if (fromBlock) return ALIASES[fromBlock] ?? fromBlock;
    return null;
}

export function resolveFenceName(info) {
    const name = String(info ?? "").trim().split(/[\s{,:]/)[0].toLowerCase();
    if (!name) return null;
    return FENCE_NAMES[name] ?? resolveMime(name) ?? resolveMime(`text/x-${name}`) ?? resolveMime(`text/${name}`);
}

/** The language of `mime` if it has been loaded, else `undefined`; `null` when it has none. */
export function loadedLanguage(mime) {
    return loaded.get(mime);
}

/** Loads the language of `mime` (from `resolveMime`). `null` when there is none. */
export function loadLanguage(mime) {
    if (loaded.has(mime)) return Promise.resolve(loaded.get(mime));
    let promise = loading.get(mime);
    if (!promise) {
        promise = (LOADERS[mime] ? LOADERS[mime]() : Promise.resolve(null)).then((syntax) => {
            const language = toLanguage(syntax);
            loaded.set(mime, language);
            return language;
        });
        promise.catch(() => loading.delete(mime));
        loading.set(mime, promise);
    }
    return promise;
}

function toLanguage(syntax) {
    if (!syntax) return null;
    if (syntax instanceof Language) return syntax;
    if (syntax instanceof LanguageSupport) return syntax.language;
    return StreamLanguage.define(syntax);
}

/** The languages of the fenced code blocks of a Markdown `code`, to be loaded before it is coloured. */
export function fencedMimes(code) {
    const mimes = new Set();
    for (const match of code.matchAll(/^[ \t>]*(?:`{3,}|~{3,})[ \t]*([^\s`]+)/gm)) {
        const mime = resolveFenceName(match[1]);
        if (mime && mime !== "text/x-markdown" && mime !== "text/x-gfm") mimes.add(mime);
    }
    return [...mimes];
}

async function buildMarkdown() {
    const { markdown, markdownLanguage } = await import("@codemirror/lang-markdown");
    return markdown({
        base: markdownLanguage,
        codeLanguages: (info) => {
            const mime = resolveFenceName(info);
            return (mime && loaded.get(mime)) || null;
        },
    });
}

export const supportedMimes = Object.keys(LOADERS);
