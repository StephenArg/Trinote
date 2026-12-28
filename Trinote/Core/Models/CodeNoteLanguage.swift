import Foundation

/// Code-note MIME options aligned with Trilium’s full catalog
/// (`packages/commons/src/lib/mime_type.ts` `MIME_TYPES_DICT`).
struct CodeNoteLanguage: Identifiable, Hashable, Sendable {
    let title: String
    let mime: String
    /// The language's name after a Markdown code fence (Trilium's `mdLanguageCode`).
    var markdownName: String?
    /// Other names a fence may use.
    var aliases: [String] = []

    var id: String { mime }

    /// Full Trilium code-note / code-block language dropdown (Plain text first, then A–Z).
    static let defaults: [CodeNoteLanguage] = [
        .init(title: String(localized: "Plain text", comment: "Language of a code note"), mime: "text/plain", markdownName: "plaintext"),
        .init(title: "ABAP (SAP)", mime: "text/x-abap", markdownName: "abap"),
        .init(title: "APL", mime: "text/apl", aliases: ["apl"]),
        .init(title: "ASN.1", mime: "text/x-ttcn-asn", aliases: ["asn.1"]),
        .init(title: "ASP.NET", mime: "application/x-aspx", aliases: ["aspx", "asp.net"]),
        .init(title: "Asterisk", mime: "text/x-asterisk"),
        .init(title: "Batch file (DOS)", mime: "application/x-bat", markdownName: "dos", aliases: ["bat", "batch"]),
        .init(title: "Brainfuck", mime: "text/x-brainfuck", markdownName: "brainfuck"),
        .init(title: "C", mime: "text/x-csrc", markdownName: "c", aliases: ["clike"]),
        .init(title: "C#", mime: "text/x-csharp", markdownName: "csharp"),
        .init(title: "C++", mime: "text/x-c++src", markdownName: "cpp"),
        .init(title: "Clojure", mime: "text/x-clojure", markdownName: "clojure"),
        .init(title: "ClojureScript", mime: "text/x-clojurescript", aliases: ["clojurescript", "cljs"]),
        .init(title: "Closure Stylesheets (GSS)", mime: "text/x-gss"),
        .init(title: "CMake", mime: "text/x-cmake", markdownName: "cmake"),
        .init(title: "Cobol", mime: "text/x-cobol", aliases: ["cobol"]),
        .init(title: "CoffeeScript", mime: "text/coffeescript", markdownName: "coffeescript"),
        .init(title: "Common Lisp", mime: "text/x-common-lisp", markdownName: "lisp"),
        .init(title: "CQL", mime: "text/x-cassandra", aliases: ["cql"]),
        .init(title: "Crystal", mime: "text/x-crystal", markdownName: "crystal"),
        .init(title: "CSS", mime: "text/css", markdownName: "css"),
        .init(title: "Cypher", mime: "application/x-cypher-query", aliases: ["cypher"]),
        .init(title: "Cython", mime: "text/x-cython", aliases: ["cython", "pyrex"]),
        .init(title: "D", mime: "text/x-d", markdownName: "d"),
        .init(title: "Dart", mime: "application/dart", markdownName: "dart"),
        .init(title: "diff", mime: "text/x-diff", markdownName: "diff"),
        .init(title: "Django", mime: "text/x-django", markdownName: "django"),
        .init(title: "Dockerfile", mime: "text/x-dockerfile", markdownName: "dockerfile"),
        .init(title: "DTD", mime: "application/xml-dtd", aliases: ["dtd"]),
        .init(title: "Dylan", mime: "text/x-dylan", aliases: ["dylan"]),
        .init(title: "EBNF", mime: "text/x-ebnf", markdownName: "ebnf"),
        .init(title: "ECL", mime: "text/x-ecl", aliases: ["ecl"]),
        .init(title: "edn", mime: "application/edn", aliases: ["edn"]),
        .init(title: "Eiffel", mime: "text/x-eiffel", aliases: ["eiffel"]),
        .init(title: "Elixir", mime: "text/x-elixir", markdownName: "elixir"),
        .init(title: "Elm", mime: "text/x-elm", markdownName: "elm"),
        .init(title: "Embedded Javascript", mime: "application/x-ejs", aliases: ["ejs"]),
        .init(title: "Embedded Ruby", mime: "application/x-erb", markdownName: "erb"),
        .init(title: "Erlang", mime: "text/x-erlang", markdownName: "erlang"),
        .init(title: "Esper", mime: "text/x-esper"),
        .init(title: "F#", mime: "text/x-fsharp", markdownName: "fsharp"),
        .init(title: "Factor", mime: "text/x-factor", aliases: ["factor"]),
        .init(title: "FCL", mime: "text/x-fcl"),
        .init(title: "Forth", mime: "text/x-forth", aliases: ["forth"]),
        .init(title: "Fortran", mime: "text/x-fortran", markdownName: "fortran"),
        .init(title: "Gas", mime: "text/x-gas", aliases: ["gas", "unix-assembly"]),
        .init(title: "GDScript (Godot)", mime: "text/x-gdscript", aliases: ["gdscript"]),
        .init(title: "Gherkin", mime: "text/x-feature", markdownName: "gherkin"),
        .init(title: "GitHub Flavored Markdown", mime: "text/x-gfm", markdownName: "markdown"),
        .init(title: "Go", mime: "text/x-go", markdownName: "go"),
        .init(title: "Groovy", mime: "text/x-groovy", markdownName: "groovy"),
        .init(title: "HAML", mime: "text/x-haml", markdownName: "haml"),
        .init(title: "Haskell", mime: "text/x-haskell", markdownName: "haskell"),
        .init(title: "Haskell (Literate)", mime: "text/x-literate-haskell", aliases: ["literate-haskell", "lhaskell", "lhs"]),
        .init(title: "Haxe", mime: "text/x-haxe", markdownName: "haxe"),
        .init(title: "HTML", mime: "text/html", markdownName: "html"),
        .init(title: "HTTP", mime: "message/http", markdownName: "http"),
        .init(title: "HXML", mime: "text/x-hxml", aliases: ["hxml"]),
        .init(title: "IDL", mime: "text/x-idl", aliases: ["idl"]),
        .init(title: "INI", mime: "text/x-ini", markdownName: "ini"),
        .init(title: "Java", mime: "text/x-java", markdownName: "java", aliases: ["java"]),
        .init(title: "Java Server Pages", mime: "application/x-jsp", markdownName: "java", aliases: ["jsp", "java-server-pages"]),
        .init(title: "JavaScript", mime: "text/javascript", markdownName: "javascript", aliases: ["js"]),
        .init(title: "JavaScript (Trilium backend)", mime: "application/javascript;env=backend", markdownName: "javascript"),
        .init(title: "JavaScript (Trilium frontend)", mime: "application/javascript;env=frontend", markdownName: "javascript"),
        .init(title: "Jinja2", mime: "text/jinja2", aliases: ["jinja", "html+jinja"]),
        .init(title: "JSON", mime: "application/json", markdownName: "json", aliases: ["json", "jsonc"]),
        .init(title: "JSON-LD", mime: "application/ld+json", markdownName: "json", aliases: ["jsonld"]),
        .init(title: "JSX", mime: "text/jsx", markdownName: "jsx", aliases: ["javascriptreact"]),
        .init(title: "Julia", mime: "text/x-julia", markdownName: "julia"),
        .init(title: "KDL", mime: "application/vnd.kdl", markdownName: "kdl"),
        .init(title: "Kotlin", mime: "text/x-kotlin", markdownName: "kotlin"),
        .init(title: "LaTeX", mime: "text/x-latex", markdownName: "latex"),
        .init(title: "LESS", mime: "text/x-less", markdownName: "less"),
        .init(title: "LiveScript", mime: "text/x-livescript", markdownName: "livescript"),
        .init(title: "Lua", mime: "text/x-lua", markdownName: "lua"),
        .init(title: "MariaDB SQL", mime: "text/x-mariadb", markdownName: "sql"),
        .init(title: "Markdown", mime: "text/x-markdown", markdownName: "markdown"),
        .init(title: "Mathematica", mime: "text/x-mathematica", markdownName: "mathematica"),
        .init(title: "mbox", mime: "application/mbox", aliases: ["mbox", "email", "eml"]),
        .init(title: "MIPS Assembler", mime: "text/x-asm-mips", markdownName: "mips"),
        .init(title: "mIRC", mime: "text/mirc", aliases: ["mirc", "mrc"]),
        .init(title: "Modelica", mime: "text/x-modelica", aliases: ["modelica"]),
        .init(title: "MS SQL", mime: "text/x-mssql", markdownName: "sql", aliases: ["tsql", "t-sql"]),
        .init(title: "mscgen", mime: "text/x-mscgen", aliases: ["mscgen"]),
        .init(title: "msgenny", mime: "text/x-msgenny"),
        .init(title: "MUMPS", mime: "text/x-mumps", aliases: ["mumps"]),
        .init(title: "MySQL", mime: "text/x-mysql", markdownName: "sql", aliases: ["mysql"]),
        .init(title: "Nginx", mime: "text/x-nginx-conf", markdownName: "nginx"),
        .init(title: "Nim", mime: "text/x-nim", markdownName: "nim"),
        .init(title: "Nix", mime: "text/x-nix", markdownName: "nix"),
        .init(title: "NSIS", mime: "text/x-nsis", markdownName: "nsis"),
        .init(title: "NTriples", mime: "application/n-triples"),
        .init(title: "Objective-C", mime: "text/x-objectivec", markdownName: "objectivec", aliases: ["objective-c", "objc"]),
        .init(title: "OCaml", mime: "text/x-ocaml", markdownName: "ocaml"),
        .init(title: "Octave", mime: "text/x-octave", aliases: ["octave", "matlab"]),
        .init(title: "Oz", mime: "text/x-oz", aliases: ["oz"]),
        .init(title: "Pascal", mime: "text/x-pascal", markdownName: "delphi"),
        .init(title: "PEG.js", mime: "text/x-pegjs", aliases: ["peg.js"]),
        .init(title: "Perl", mime: "text/x-perl", aliases: ["perl"]),
        .init(title: "PGP", mime: "application/pgp"),
        .init(title: "PHP", mime: "text/x-php", aliases: ["php"]),
        .init(title: "Pig", mime: "text/x-pig", aliases: ["piglatin"]),
        .init(title: "PLSQL", mime: "text/x-plsql", markdownName: "sql", aliases: ["plsql"]),
        .init(title: "PostgreSQL", mime: "text/x-pgsql", markdownName: "pgsql"),
        .init(title: "PowerShell", mime: "application/x-powershell", markdownName: "powershell"),
        .init(title: "Properties files", mime: "text/x-properties", markdownName: "properties"),
        .init(title: "ProtoBuf", mime: "text/x-protobuf", markdownName: "protobuf"),
        .init(title: "Pug", mime: "text/x-pug", aliases: ["pug"]),
        .init(title: "Puppet", mime: "text/x-puppet", markdownName: "puppet"),
        .init(title: "Python", mime: "text/x-python", markdownName: "python", aliases: ["py"]),
        .init(title: "Q", mime: "text/x-q", markdownName: "q"),
        .init(title: "R", mime: "text/x-rsrc", markdownName: "r"),
        .init(title: "RegEx", mime: "text/x-regex", markdownName: "regex", aliases: ["regexp"]),
        .init(title: "reStructuredText", mime: "text/x-rst", aliases: ["restructuredtext", "rst"]),
        .init(title: "RPM Changes", mime: "text/x-rpm-changes"),
        .init(title: "RPM Spec", mime: "text/x-rpm-spec", aliases: ["rpm-spec", "specfile"]),
        .init(title: "Ruby", mime: "text/x-ruby", markdownName: "ruby"),
        .init(title: "Rust", mime: "text/x-rustsrc", markdownName: "rust"),
        .init(title: "SAS", mime: "text/x-sas", markdownName: "sas"),
        .init(title: "Sass", mime: "text/x-sass", aliases: ["sass"]),
        .init(title: "Scala", mime: "text/x-scala", aliases: ["scala"]),
        .init(title: "Scheme", mime: "text/x-scheme", aliases: ["scheme"]),
        .init(title: "SCSS", mime: "text/x-scss", markdownName: "scss"),
        .init(title: "Shell (bash)", mime: "text/x-sh", markdownName: "sh", aliases: ["bash", "shell", "shellscript", "zsh"]),
        .init(title: "Sieve", mime: "application/sieve", aliases: ["sieve"]),
        .init(title: "Slim", mime: "text/x-slim", aliases: ["slim"]),
        .init(title: "Smalltalk", mime: "text/x-stsrc", markdownName: "smalltalk"),
        .init(title: "Smarty", mime: "text/x-smarty", aliases: ["smarty"]),
        .init(title: "SML", mime: "text/x-sml", markdownName: "sml"),
        .init(title: "Solr", mime: "text/x-solr"),
        .init(title: "Soy", mime: "text/x-soy", aliases: ["soy", "closure-templates"]),
        .init(title: "SPARQL", mime: "application/sparql-query", aliases: ["sparql"]),
        .init(title: "Spreadsheet", mime: "text/x-spreadsheet", aliases: ["excel", "formula"]),
        .init(title: "SQL", mime: "text/x-sql", markdownName: "sql", aliases: ["sql"]),
        .init(title: "SQLite", mime: "text/x-sqlite", markdownName: "sql"),
        .init(title: "SQLite (Trilium)", mime: "text/x-sqlite;schema=trilium", markdownName: "sql"),
        .init(title: "Squirrel", mime: "text/x-squirrel", aliases: ["squirrel"]),
        .init(title: "sTeX", mime: "text/x-stex", aliases: ["tex"]),
        .init(title: "Stylus", mime: "text/x-styl", markdownName: "stylus"),
        .init(title: "Swift", mime: "text/x-swift", aliases: ["swift"]),
        .init(title: "SystemVerilog", mime: "text/x-systemverilog", aliases: ["systemverilog"]),
        .init(title: "Tcl", mime: "text/x-tcl", markdownName: "tcl"),
        .init(title: "Terraform (HCL)", mime: "text/x-hcl", markdownName: "terraform", aliases: ["hcl"]),
        .init(title: "Textile", mime: "text/x-textile", aliases: ["textile"]),
        .init(title: "TiddlyWiki", mime: "text/x-tiddlywiki"),
        .init(title: "Tiki wiki", mime: "text/tiki"),
        .init(title: "TOML", mime: "text/x-toml", markdownName: "toml"),
        .init(title: "Tornado", mime: "text/x-tornado"),
        .init(title: "Trilium Log", mime: "text/x-trilium-log"),
        .init(title: "Trilium Search Query", mime: "text/x-trilium-search"),
        .init(title: "troff", mime: "text/troff", aliases: ["roff", "troff", "groff", "nroff", "manpage"]),
        .init(title: "TTCN", mime: "text/x-ttcn", aliases: ["ttcn", "ttcn3"]),
        .init(title: "TTCN_CFG", mime: "text/x-ttcn-cfg"),
        .init(title: "Turtle", mime: "text/turtle", aliases: ["turtle"]),
        .init(title: "Twig", mime: "text/x-twig", markdownName: "twig"),
        .init(title: "TypeScript", mime: "application/typescript", markdownName: "typescript", aliases: ["ts"]),
        .init(title: "TypeScript-JSX", mime: "text/typescript-jsx", aliases: ["tsx", "typescriptreact"]),
        .init(title: "VB.NET", mime: "text/x-vb", markdownName: "vbnet", aliases: ["vb"]),
        .init(title: "VBScript", mime: "text/vbscript", markdownName: "vbscript"),
        .init(title: "Velocity", mime: "text/velocity", aliases: ["velocity", "vtl"]),
        .init(title: "Verilog", mime: "text/x-verilog", markdownName: "verilog"),
        .init(title: "VHDL", mime: "text/x-vhdl", markdownName: "vhdl"),
        .init(title: "Vue.js Component", mime: "text/x-vue", aliases: ["vue"]),
        .init(title: "Web IDL", mime: "text/x-webidl", aliases: ["webidl"]),
        .init(title: "XML", mime: "text/xml", markdownName: "xml"),
        .init(title: "XQuery", mime: "application/xquery", markdownName: "xquery"),
        .init(title: "xu", mime: "text/x-xu"),
        .init(title: "Yacas", mime: "text/x-yacas"),
        .init(title: "YAML", mime: "text/x-yaml", markdownName: "yaml", aliases: ["yml", "dockercompose"]),
        .init(title: "Z80", mime: "text/x-z80"),
    ]

    /// The class of a code block without a known language: Trilium finds the language itself.
    static let automaticCodeBlockLanguage = "text-x-trilium-auto"

    /// Languages by the names Markdown fences use; an alias wins over another language's name, and the first of
    /// several with the same name (plain JavaScript before Trilium's script kinds) over the rest.
    private static let byMarkdownName: [String: CodeNoteLanguage] = {
        var names: [String: CodeNoteLanguage] = [:]
        for language in defaults {
            for alias in language.aliases { names[alias] = language }
        }
        for language in defaults {
            if let name = language.markdownName, names[name] == nil { names[name] = language }
        }
        return names
    }()

    static func named(inMarkdown name: String) -> CodeNoteLanguage? {
        byMarkdownName[name] ?? byMarkdownName[name.lowercased()]
    }

    /// The language of a code block in a text note as Trilium writes it: `text-x-python` for `text/x-python`.
    static func codeBlockLanguage(forMime mime: String) -> String {
        mime.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
    }

    /// The code block language for the name after a Markdown fence (`python`, `js`).
    static func codeBlockLanguage(forMarkdownName name: String) -> String {
        named(inMarkdown: name).map { codeBlockLanguage(forMime: $0.mime) } ?? automaticCodeBlockLanguage
    }

    /// Friendly title for a note’s MIME, falling back to a cleaned mime token.
    static func displayTitle(for mime: String) -> String {
        let key = mime.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let match = defaults.first(where: { $0.mime.lowercased() == key }) {
            return match.title
        }
        if key == "text/markdown" {
            return "Markdown"
        }
        var lang = mime
            .replacingOccurrences(of: "text/x-", with: "")
            .replacingOccurrences(of: "text/", with: "")
            .replacingOccurrences(of: "application/", with: "")
            .replacingOccurrences(of: "x-", with: "")
        if let semi = lang.firstIndex(of: ";") {
            lang = String(lang[..<semi])
        }
        if lang.isEmpty || lang == "plain" {
            return String(localized: "Plain text", comment: "Language of a code note")
        }
        return lang.capitalized
    }

    static func isMarkdownMime(_ mime: String) -> Bool {
        mime.lowercased().contains("markdown") || mime.lowercased() == "text/x-gfm"
    }
}
