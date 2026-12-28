// Grammars for languages that CodeMirror has none for. Written for Trinote.

import { mkPython } from "@codemirror/legacy-modes/mode/python";

function words(text) {
    return new Set(text.trim().split(/\s+/));
}

const BATCH_KEYWORDS = words(`
    call do echo else endlocal equ errorlevel exist exit for geq goto gtr if in leq lss neq not off on pause
    setlocal shift defined cmdextversion`);
const BATCH_COMMANDS = words(`
    assoc attrib break cd chcp chdir choice cls cmd color copy date del dir erase fc find findstr ftype md mkdir
    mklink move msg net path ping popd powershell prompt pushd rd reg ren rename replace rmdir robocopy sc
    schtasks set start taskkill tasklist time timeout title tree type ver verify vol where whoami wmic xcopy`);

export const batch = {
    name: "batch",
    startState: () => ({ isStart: true }),
    token(stream, state) {
        if (stream.sol()) state.isStart = true;
        if (stream.eatSpace()) return null;
        if (state.isStart) {
            stream.eat("@");
            if (stream.match(/^rem(?=\s|$)/i) || stream.match(/^::/)) {
                stream.skipToEnd();
                return "comment";
            }
            if (stream.match(/^:[^\s:]+/)) {
                state.isStart = false;
                return "labelName";
            }
            if (stream.current() === "@") return "operator";
        }
        if (stream.match(/^%%~?[a-z]*[a-z]/i) || stream.match(/^%~?[a-z]*\d/i) || stream.match(/^%\*/)
            || stream.match(/^%[^%\s]+%/) || stream.match(/^![^!\s]+!/)) {
            state.isStart = false;
            return "variableName.special";
        }
        if (stream.match(/^"[^"]*"?/)) {
            state.isStart = false;
            return "string";
        }
        if (stream.match(/^\d+\b/)) return "number";
        if (stream.match(/^(?:&&|\|\||[&|(])/)) {
            state.isStart = true;
            return "operator";
        }
        if (stream.match(/^(?:==|[<>)^=])/)) return "operator";
        if (stream.match(/^\/[\w?]+/)) return "attributeName";
        if (stream.match(/^[\w.$-]+/)) {
            const word = stream.current().toLowerCase();
            const isStart = state.isStart;
            state.isStart = /^(?:do|else)$/.test(word);
            if (BATCH_KEYWORDS.has(word)) return "keyword";
            if (isStart && BATCH_COMMANDS.has(word)) return "variableName.standard";
            return null;
        }
        stream.next();
        return null;
    },
    languageData: { commentTokens: { line: "REM " } },
};

export const gdscript = mkPython({
    extra_keywords: `class_name const enum export extends func match master onready preload puppet remote
        remotesync setget signal static tool var void when super self`.trim().split(/\s+/),
    extra_builtins: `AABB Array Basis Callable Color Dictionary Node Node2D Node3D NodePath PackedByteArray
        PackedScene Plane Quaternion Rect2 Resource Signal String StringName Transform2D Transform3D Vector2 Vector2i
        Vector3 Vector3i Vector4 abs ceil clamp cos deg_to_rad emit_signal floor get_node lerp load max min print
        printerr prints push_error push_warning rad_to_deg randf randi randomize round sign sin sqrt str tan
        typeof bool float int null`.trim().split(/\s+/),
});

export const ini = {
    name: "ini",
    startState: () => ({ isValue: false }),
    token(stream, state) {
        if (stream.sol()) state.isValue = false;
        if (stream.eatSpace()) return null;
        if (!state.isValue) {
            if (stream.match(/^[;#].*/)) return "comment";
            if (stream.match(/^\[[^\]]*\]?/)) return "heading";
            if (stream.match(/^[=:]/)) {
                state.isValue = true;
                return "operator";
            }
            stream.match(/^[^=:]+/);
            return "propertyName";
        }
        if (stream.match(/^[;#].*/)) return "comment";
        if (stream.match(/^"(?:[^"\\]|\\.)*"?/) || stream.match(/^'(?:[^'\\]|\\.)*'?/)) return "string";
        if (stream.match(/^[-+]?\d+(?:\.\d+)?(?=\s|$)/)) return "number";
        if (stream.match(/^(?:true|false|yes|no|on|off|null|none)(?=\s|$)/i)) return "atom";
        stream.match(/^[^\s"';#]+/) || stream.next();
        return "string";
    },
    languageData: { commentTokens: { line: ";" } },
};

export const regex = {
    name: "regex",
    startState: () => ({ isInSet: false }),
    token(stream, state) {
        if (stream.sol()) state.isInSet = false;
        if (stream.match(/^\\(?:[dDwWsSbBAzZGRhHvVXK]|[pP]\{[^}]*\}|[pP]\w)/)) return "className";
        if (stream.match(/^\\(?:k<[^>]*>|k\{[^}]*\}|g\{?[\w-]+\}?|[1-9]\d?)/)) return "variableName";
        if (stream.match(/^\\(?:x\{[^}]*\}|x[\da-f]{2}|u\{[^}]*\}|u[\da-f]{4}|c[A-Z]|.)/i)) return "escape";
        if (state.isInSet) {
            if (stream.eat("]")) {
                state.isInSet = false;
                return "bracket";
            }
            if (stream.match(/^\[:\^?\w+:\]/)) return "className";
            if (stream.eat("-")) return "operator";
            stream.next();
            return "string";
        }
        if (stream.match(/^\[\^?\]?/)) {
            state.isInSet = true;
            return "bracket";
        }
        if (stream.match(/^\(\?#[^)]*\)?/)) return "comment";
        if (stream.match(/^\(\?(?:P?<[\w]+>|'\w+')/)) return "variableName.definition";
        if (stream.match(/^\((?:\?(?:[:=!>|]|<[=!]|[a-zA-Z^-]+[:)]))?/) || stream.eat(")")) return "bracket";
        if (stream.match(/^(?:[*+?]|\{\d*,?\d*\})[?+]?/)) return "number";
        if (stream.match(/^[|]/)) return "operator";
        if (stream.match(/^[\^$]/)) return "keyword";
        if (stream.eat(".")) return "atom";
        stream.next();
        return null;
    },
};

const ABAP_KEYWORDS = words(`
    add append as ascending assign assigning at authority-check begin between by call case changing check class
    clear cl_ close collect color column commit compute concatenate condense constants continue controls convert
    create data default define delete describe descending display do else elseif end endat endcase endclass enddo
    endform endfunction endif endinterface endloop endmethod endmodule endprovide endselect endtry endwhile entry
    exception exceptions exit export exporting extract field-symbols fields final find first for form format from
    function get group handler hide id if implementation import importing in include inheriting initial initialization
    inner insert interface interfaces into is join key leave left length like lines loop message method methods
    modify module move move-corresponding new next no not number object occurs of on open optional or order others
    outer output overlay pack parameter parameters perform position private program protected provide public raise
    raising ranges read receive redefinition ref reference refresh reject replace report resolution return returning
    rollback section select select-options selection selection-screen separated set shift single sort split
    start-of-selection standard static statics stop structure submit subtract suppress table tables then times to
    transfer translate transporting try type type-pools types uline unassign unpack up update using value values
    when where while with work write xor and eq ne lt gt le ge cp np co cn ca na cs ns bt nb`);
const ABAP_TYPES = words("c d f i n p t x string xstring int8 decfloat16 decfloat34 abap_bool");

export const abap = {
    name: "abap",
    token(stream) {
        if (stream.sol() && stream.eat("*")) {
            stream.skipToEnd();
            return "comment";
        }
        if (stream.eatSpace()) return null;
        if (stream.eat("\"")) {
            stream.skipToEnd();
            return "comment";
        }
        if (stream.match(/^'(?:[^']|'')*'?/) || stream.match(/^`[^`]*`?/) || stream.match(/^\|[^|]*\|?/)) return "string";
        if (stream.match(/^\d+(?:\.\d+)?\b/)) return "number";
        if (stream.match(/^<[\w-]+>/)) return "variableName.special";
        if (stream.match(/^(?:=>|->|<=|>=|<>|[-+*/=<>&?])/)) return "operator";
        if (stream.match(/^[\w][\w-]*/)) {
            const word = stream.current().toLowerCase();
            if (ABAP_KEYWORDS.has(word)) return "keyword";
            if (ABAP_TYPES.has(word)) return "typeName";
            if (word === "abap_true" || word === "abap_false" || word.startsWith("sy-")) return "atom";
            return "variableName";
        }
        stream.next();
        return null;
    },
    languageData: { commentTokens: { line: "\"" } },
};
