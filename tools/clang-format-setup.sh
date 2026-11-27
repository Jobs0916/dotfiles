#!/usr/bin/env bash
#
# clang-format-setup.sh
#
# Genera un archivo .clang-format en el directorio donde se encuentra el
# Makefile del proyecto y, opcionalmente, formatea los fuentes C/C++ con él.
#
# Uso rápido (interactivo):
#   ./clang-format-setup.sh
#
# Uso no interactivo:
#   ./clang-format-setup.sh --style Google --set IndentWidth=4 --set ColumnLimit=100 --format
#
# Autor: dotfiles/tools
# Versión: 1.0.0

set -u -o pipefail

if ((BASH_VERSINFO[0] < 4)); then
    printf 'Este script requiere bash 4 o superior.\n' >&2
    exit 1
fi

SCRIPT_NAME="$(basename "$0")"
SCRIPT_VERSION="1.0.0"

# ---------------------------------------------------------------------------
# Colores (solo si la salida es una terminal)
# ---------------------------------------------------------------------------
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    RED=$'\033[0;31m'
    GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'
    BLUE=$'\033[0;34m'
    BOLD=$'\033[1m'
    NC=$'\033[0m'
else
    RED='' GREEN='' YELLOW='' BLUE='' BOLD='' NC=''
fi

info()  { printf '%s[INFO]%s  %s\n' "$BLUE" "$NC" "$*"; }
ok()    { printf '%s[ OK ]%s  %s\n' "$GREEN" "$NC" "$*"; }
warn()  { printf '%s[AVISO]%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
die()   { printf '%s[ERROR]%s %s\n' "$RED" "$NC" "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# Estilos clásicos
# ---------------------------------------------------------------------------
STYLES=(LLVM Google Chromium Mozilla WebKit Microsoft GNU)
STYLE_DESC=(
    "Base del proyecto LLVM (2 espacios, 80 columnas)"
    "Guía de estilo Google C++ (2 espacios, 80 columnas)"
    "Derivado de Google para Chromium (2 espacios, 80 columnas)"
    "Estilo Gecko/Mozilla (2 espacios, 80 columnas)"
    "Estilo WebKit (4 espacios, sin límite de columna)"
    "Estilo Microsoft (4 espacios, 120 columnas)"
    "Estilo GNU (2 espacios, 79 columnas)"
)

# ---------------------------------------------------------------------------
# Valores por defecto de respaldo (clang-format 18) por si clang-format no
# está instalado. Orden: AccessModifierOffset BreakBeforeBraces ColumnLimit
# IndentCaseLabels IndentWidth MaxEmptyLinesToKeep PointerAlignment UseTab
# ---------------------------------------------------------------------------
fallback_default() {
    local style="$1" key="$2"
    local -a vals

    case "$style" in
        LLVM)      vals=(-2 Attach  80 false 2 1 Right Never) ;;
        Google)    vals=(-1 Attach  80 true  2 1 Left  Never) ;;
        Chromium)  vals=(-1 Attach  80 true  2 1 Left  Never) ;;
        Mozilla)   vals=(-2 Mozilla 80 true  2 1 Left  Never) ;;
        WebKit)    vals=(-4 WebKit   0 false 4 1 Left  Never) ;;
        Microsoft) vals=(-2 Custom 120 false 4 1 Right Never) ;;
        GNU)       vals=(-2 GNU     79 false 2 1 Right Never) ;;
        *) return 1 ;;
    esac

    case "$key" in
        AccessModifierOffset) printf '%s\n' "${vals[0]}" ;;
        BreakBeforeBraces)    printf '%s\n' "${vals[1]}" ;;
        ColumnLimit)          printf '%s\n' "${vals[2]}" ;;
        IndentCaseLabels)     printf '%s\n' "${vals[3]}" ;;
        IndentWidth)          printf '%s\n' "${vals[4]}" ;;
        MaxEmptyLinesToKeep)  printf '%s\n' "${vals[5]}" ;;
        PointerAlignment)     printf '%s\n' "${vals[6]}" ;;
        UseTab)               printf '%s\n' "${vals[7]}" ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Opciones de línea de comandos
# ---------------------------------------------------------------------------
TARGET_DIR=""
BASE_STYLE=""
ASSUME_YES=0
ACTION=""            # format | diff | config
FORCE=0
NO_BACKUP=0
VERBOSE=0
INTERACTIVE=1
declare -a SET_PAIRS=()

usage() {
    cat <<EOF
${BOLD}$SCRIPT_NAME $SCRIPT_VERSION${NC}
Genera un archivo .clang-format junto al Makefile del proyecto y formatea
los fuentes C/C++ con él.

${BOLD}USO${NC}
  $SCRIPT_NAME [OPCIONES] [DIRECTORIO]

${BOLD}OPCIONES${NC}
  -d, --dir DIR          Directorio del proyecto (debe contener el Makefile).
                         Si se omite, se busca un Makefile desde el directorio
                         actual hacia arriba.
  -s, --style ESTILO     Estilo base: LLVM, Google, Chromium, Mozilla, WebKit,
                         Microsoft o GNU. Si se omite, se muestra un menú.
      --set CLAVE=VALOR  Añade o sobrescribe un valor del .clang-format.
                         Se puede repetir varias veces.
  -y, --yes              No hacer preguntas: usa Google si no se indicó estilo
                         y los valores por defecto del estilo.
      --format           Formatear los archivos en el sitio tras generar el
                         archivo.
      --diff             Mostrar las diferencias sin modificar los archivos.
      --config-only      Solo generar el .clang-format (no formatear).
  -f, --force            Sobrescribir un .clang-format existente sin preguntar
                         (siempre se guarda una copia de seguridad).
      --no-backup        No guardar copia del .clang-format anterior.
      --list-styles      Mostrar los estilos disponibles y salir.
  -v, --verbose          Mostrar cada archivo procesado.
  -V, --version          Mostrar la versión y salir.
  -h, --help             Mostrar esta ayuda.

${BOLD}VALORES FRECUENTES${NC}
  IndentWidth=4            Ancho de indentación.
  ColumnLimit=100          Límite de columna (0 = sin límite).
  UseTab=ForIndentation    Never, ForIndentation, ForContinuationAndIndentation,
                           AlignWithSpaces o Always.
  BreakBeforeBraces=Allman Attach, Linux, Mozilla, Stroustrup, Allman, GNU,
                           WebKit o Custom.
  PointerAlignment=Left    Left, Right o Middle.
  AccessModifierOffset=-2  Desplazamiento de public/private/protected.
  IndentCaseLabels=true    Indentar las etiquetas de case.
  MaxEmptyLinesToKeep=1    Máximo de líneas vacías consecutivas.

${BOLD}EJEMPLOS${NC}
  $SCRIPT_NAME
  $SCRIPT_NAME --style Google --set IndentWidth=4 --set ColumnLimit=100
  $SCRIPT_NAME --dir ~/proyecto --style LLVM --set UseTab=ForIndentation --format
  $SCRIPT_NAME --style Mozilla --diff

${BOLD}CÓDIGOS DE SALIDA${NC}
  0  Todo correcto.
  1  Error (no hay Makefile, configuración inválida, fallo de clang-format...).
EOF
}

parse_set_pair() {
    local pair="$1"
    local key value

    if [[ ! "$pair" =~ ^([A-Za-z][A-Za-z0-9_]*)[[:space:]]*[=:][[:space:]]*(.*)$ ]]; then
        die "Valor --set inválido: '$pair'. Usa CLAVE=VALOR (p. ej. IndentWidth=4)."
    fi
    key="${BASH_REMATCH[1]}"
    value="${BASH_REMATCH[2]}"

    if [[ -z "$value" ]]; then
        die "El valor de '$key' no puede estar vacío."
    fi

    SET_PAIRS+=("$key=$value")
}

while (($#)); do
    case "$1" in
        -h|--help)      usage; exit 0 ;;
        -V|--version)   printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"; exit 0 ;;
        --list-styles)
            printf '%sEstilos clásicos disponibles:%s\n' "$BOLD" "$NC"
            for i in "${!STYLES[@]}"; do
                printf '  %d) %-10s %s\n' "$((i + 1))" "${STYLES[$i]}" "${STYLE_DESC[$i]}"
            done
            exit 0
            ;;
        -d|--dir)
            [[ $# -ge 2 ]] || die "Falta el argumento de $1."
            TARGET_DIR="$2"; shift 2 ;;
        --dir=*)        TARGET_DIR="${1#*=}"; shift ;;
        -s|--style)
            [[ $# -ge 2 ]] || die "Falta el argumento de $1."
            BASE_STYLE="$2"; shift 2 ;;
        --style=*)      BASE_STYLE="${1#*=}"; shift ;;
        --set)
            [[ $# -ge 2 ]] || die "Falta el argumento de --set."
            parse_set_pair "$2"; shift 2 ;;
        --set=*)        parse_set_pair "${1#*=}"; shift ;;
        -y|--yes)       ASSUME_YES=1; shift ;;
        --format)       ACTION="format"; shift ;;
        --diff)         ACTION="diff"; shift ;;
        --config-only)  ACTION="config"; shift ;;
        -f|--force)     FORCE=1; shift ;;
        --no-backup)    NO_BACKUP=1; shift ;;
        -v|--verbose)   VERBOSE=1; shift ;;
        --)             shift; break ;;
        -*)             die "Opción desconocida: $1 (usa --help)." ;;
        *)
            if [[ -z "$TARGET_DIR" ]]; then
                TARGET_DIR="$1"
            else
                die "Argumento inesperado: $1"
            fi
            shift ;;
    esac
done

if (($#)); then
    [[ -z "$TARGET_DIR" ]] || die "Argumento inesperado: $1"
    TARGET_DIR="$1"
fi

[[ -t 0 ]] || INTERACTIVE=0

# ---------------------------------------------------------------------------
# Utilidades
# ---------------------------------------------------------------------------
canonical_style() {
    local candidate="${1,,}" s
    for s in "${STYLES[@]}"; do
        if [[ "${s,,}" == "$candidate" ]]; then
            printf '%s\n' "$s"
            return 0
        fi
    done
    return 1
}

has_makefile() {
    local dir="$1"
    [[ -f "$dir/GNUmakefile" || -f "$dir/Makefile" || -f "$dir/makefile" ]]
}

makefile_path() {
    local dir="$1" name
    for name in GNUmakefile Makefile makefile; do
        if [[ -f "$dir/$name" ]]; then
            printf '%s\n' "$dir/$name"
            return 0
        fi
    done
    return 1
}

# Devuelve (por stdout) el directorio del Makefile. Los avisos van a stderr.
resolve_project_dir() {
    local start="$1" d nearest=""

    [[ -d "$start" ]] || die "El directorio no existe: $start"
    start="$(cd "$start" && pwd)" || die "No se puede acceder a: $start"

    if has_makefile "$start"; then
        printf '%s\n' "$start"
        return 0
    fi

    if [[ -n "$TARGET_DIR" ]]; then
        # Se indicó un directorio explícito: no se busca en los padres.
        return 1
    fi

    d="$(dirname "$start")"
    while :; do
        if has_makefile "$d"; then
            nearest="$d"
            break
        fi
        [[ "$d" == "/" ]] && break
        d="$(dirname "$d")"
    done

    if [[ -n "$nearest" ]]; then
        printf '[INFO]  Makefile encontrado en %s\n' "$nearest" >&2
        printf '%s\n' "$nearest"
        return 0
    fi

    # Sin Makefile: en modo interactivo se ofrece usar el directorio actual.
    if ((INTERACTIVE)); then
        warn "No se encontró ningún Makefile desde $start hacia arriba."
        if ask_yes_no "¿Usar $start de todos modos?" "n"; then
            printf '%s\n' "$start"
            return 0
        fi
    fi
    return 1
}

ask_yes_no() {
    # $1 = pregunta, $2 = respuesta por defecto (s/n)
    local prompt="$1" default="$2" answer suffix
    if [[ "${default,,}" == "s" ]]; then suffix="[S/n]"; else suffix="[s/N]"; fi

    while :; do
        read -r -p "$prompt $suffix: " answer || return 1
        answer="${answer:-$default}"
        case "${answer,,}" in
            s|si|sí|y|yes|1) return 0 ;;
            n|no|0)          return 1 ;;
            *) warn "Responde 's' o 'n'." ;;
        esac
    done
}

detect_clang_format() {
    local candidate

    if [[ -n "${CLANG_FORMAT:-}" ]]; then
        if command -v "$CLANG_FORMAT" >/dev/null 2>&1; then
            CF_BIN="$(command -v "$CLANG_FORMAT")"
            return 0
        fi
        die "CLANG_FORMAT='$CLANG_FORMAT' no es ejecutable."
    fi

    for candidate in clang-format clang-format-21 clang-format-20 clang-format-19 \
                     clang-format-18 clang-format-17 clang-format-16 clang-format-15 \
                     clang-format-14 clang-format-13 clang-format-12 clang-format-11 \
                     clang-format-10 clang-format-9 clang-format-8; do
        if command -v "$candidate" >/dev/null 2>&1; then
            CF_BIN="$(command -v "$candidate")"
            return 0
        fi
    done
    return 1
}

get_style_default() {
    local key="$1"
    local value

    if [[ -n "$STYLE_DUMP" ]]; then
        value="$(awk -v k="$key" '
            index($0, k ":") == 1 {
                sub(/^[^:]*:[ \t]*/, "")
                sub(/[ \t]+#.*$/, "")
                sub(/[ \t]+$/, "")
                print
                exit
            }' <<<"$STYLE_DUMP")"
        if [[ -n "$value" ]]; then
            printf '%s\n' "$value"
            return 0
        fi
    fi

    fallback_default "$BASE_STYLE" "$key"
}

# ---------------------------------------------------------------------------
# Overrides
# ---------------------------------------------------------------------------
declare -A OVERRIDES=()
declare -A OVERRIDE_SEEN=()
declare -a OVERRIDE_ORDER=()

add_override() {
    local key="$1" value="$2"

    if [[ "$key" == "BasedOnStyle" ]]; then
        die "No uses BasedOnStyle como valor personalizado; indica el estilo con --style."
    fi
    if [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]]; then
        die "El valor de '$key' no puede contener saltos de línea."
    fi

    if [[ -z "${OVERRIDE_SEEN[$key]:-}" ]]; then
        OVERRIDE_ORDER+=("$key")
        OVERRIDE_SEEN["$key"]=1
    fi
    OVERRIDES["$key"]="$value"
}

yaml_render_value() {
    local value="$1"

    # Si el usuario ya lo entrecomilló, respetar sus comillas.
    if [[ ${#value} -ge 2 ]] &&
       { [[ "${value:0:1}" == '"' && "${value: -1}" == '"' ]] ||
         [[ "${value:0:1}" == "'" && "${value: -1}" == "'" ]]; }; then
        printf '%s' "$value"
        return 0
    fi

    # Valores simples (números, enums, rutas) se escriben tal cual.
    if [[ "$value" =~ ^[A-Za-z0-9_./+-]+$ ]]; then
        printf '%s' "$value"
        return 0
    fi

    # El resto se entrecomilla para que YAML no lo interprete.
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf '"%s"' "$value"
}

current_default() {
    local key="$1"
    if [[ -n "${OVERRIDES[$key]+x}" ]]; then
        printf '%s\n' "${OVERRIDES[$key]}"
    else
        get_style_default "$key"
    fi
}

ask_int_override() {
    local key="$1" label="$2" min="${3:-}" default answer
    default="$(current_default "$key")"

    while :; do
        read -r -p "  $label [$default]: " answer || return 1
        [[ -z "$answer" ]] && return 0
        if [[ ! "$answer" =~ ^-?[0-9]+$ ]]; then
            warn "Introduce un número entero."
            continue
        fi
        if [[ -n "$min" ]] && ((answer < min)); then
            warn "El valor mínimo es $min."
            continue
        fi
        add_override "$key" "$answer"
        return 0
    done
}

ask_enum_override() {
    local key="$1" label="$2"
    shift 2
    local -a options=("$@")
    local default answer option i
    default="$(current_default "$key")"

    printf '\n  %s%s%s (actual: %s)\n' "$BOLD" "$label" "$NC" "$default"
    for i in "${!options[@]}"; do
        printf '     %d) %s\n' "$((i + 1))" "${options[$i]}"
    done

    while :; do
        read -r -p "  Valor [Enter = $default]: " answer || return 1
        [[ -z "$answer" ]] && return 0

        if [[ "$answer" =~ ^[0-9]+$ ]] && ((answer >= 1 && answer <= ${#options[@]})); then
            add_override "$key" "${options[$((answer - 1))]}"
            return 0
        fi
        for option in "${options[@]}"; do
            if [[ "${answer,,}" == "${option,,}" ]]; then
                add_override "$key" "$option"
                return 0
            fi
        done
        warn "Opción no válida."
    done
}

ask_bool_override() {
    local key="$1" label="$2" default answer suffix
    default="$(current_default "$key")"

    if [[ "$default" == "true" ]]; then suffix="[S/n]"; else suffix="[s/N]"; fi

    while :; do
        read -r -p "  $label $suffix: " answer || return 1
        if [[ -z "$answer" ]]; then
            return 0
        fi
        case "${answer,,}" in
            s|si|sí|y|yes|1|true)  add_override "$key" "true";  return 0 ;;
            n|no|0|false)          add_override "$key" "false"; return 0 ;;
            *) warn "Responde 's' o 'n'." ;;
        esac
    done
}

ask_extra_values() {
    local line key value

    printf '\n  Puedes añadir cualquier opción de clang-format con Clave=Valor\n'
    printf '  (vacío para terminar). Ejemplo: AllowShortIfStatementsOnASingleLine=Never\n'

    while :; do
        read -r -p "  > " line || break
        [[ -z "$line" ]] && break

        if [[ ! "$line" =~ ^([A-Za-z][A-Za-z0-9_]*)[[:space:]]*[=:][[:space:]]*(.+)$ ]]; then
            warn "Formato inválido. Usa Clave=Valor."
            continue
        fi
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        add_override "$key" "$value"
        printf '     %s = %s\n' "$key" "$value"
    done
}

customize_style() {
    printf '\n%sPersonalización de valores%s\n' "$BOLD" "$NC"
    printf '  Pulsa Enter para conservar el valor del estilo base.\n'

    ask_int_override IndentWidth        "Ancho de indentación"                 1 || return 1
    ask_int_override ColumnLimit        "Límite de columna (0 = sin límite)"   0 || return 1
    ask_enum_override UseTab            "Uso de tabulaciones" \
        Never ForIndentation ForContinuationAndIndentation AlignWithSpaces Always || return 1
    ask_enum_override BreakBeforeBraces "Estilo de llaves" \
        Attach Linux Mozilla Stroustrup Allman GNU WebKit Custom || return 1
    ask_enum_override PointerAlignment  "Alineación de punteros" \
        Left Right Middle || return 1
    ask_int_override AccessModifierOffset "Desplazamiento de modificadores de acceso" || return 1
    ask_bool_override IndentCaseLabels   "¿Indentar etiquetas de case?" || return 1
    ask_int_override MaxEmptyLinesToKeep "Máximo de líneas vacías consecutivas" 0 || return 1

    printf '\n'
    if ask_yes_no "¿Añadir otros valores personalizados?" "n"; then
        ask_extra_values
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Selección de estilo
# ---------------------------------------------------------------------------
choose_style() {
    local answer i

    printf '\n%sSelecciona el estilo base%s\n' "$BOLD" "$NC"
    for i in "${!STYLES[@]}"; do
        printf '  %d) %-10s %s\n' "$((i + 1))" "${STYLES[$i]}" "${STYLE_DESC[$i]}"
    done

    while :; do
        read -r -p "  Estilo [2 = Google]: " answer || die "Entrada cancelada."
        answer="${answer:-2}"

        if [[ "$answer" =~ ^[0-9]+$ ]] && ((answer >= 1 && answer <= ${#STYLES[@]})); then
            BASE_STYLE="${STYLES[$((answer - 1))]}"
            return 0
        fi
        if canonical_style "$answer" >/dev/null 2>&1; then
            BASE_STYLE="$(canonical_style "$answer")"
            return 0
        fi
        warn "Estilo no válido. Elige un número del 1 al ${#STYLES[@]} o un nombre."
    done
}

# ---------------------------------------------------------------------------
# Archivos fuente
# ---------------------------------------------------------------------------
collect_files() {
    local dir="$1"
    local -a extensions=(c h cc cp cpp cxx 'c++' hh hpp hxx 'h++' inc inl ipp tpp cu cuh m mm)

    if git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        local -a pathspec=() ext
        for ext in "${extensions[@]}"; do
            pathspec+=("*.${ext}")
        done
        git -C "$dir" ls-files -z --cached --others --exclude-standard -- "${pathspec[@]}" 2>/dev/null |
            while IFS= read -r -d '' file; do
                [[ -f "$dir/$file" ]] || continue
                case "/$file/" in
                    */.git/*|*/build/*|*/cmake-build-*/*|*/node_modules/*|*/third_party/*|*/vendor/*|*/deps/*|*/.cache/*)
                        continue
                        ;;
                esac
                printf '%s/%s\0' "${dir%/}" "$file"
            done
    else
        find "$dir" \
            \( -type d \( -name .git -o -name build -o -name 'cmake-build-*' \
                -o -name node_modules -o -name third_party -o -name vendor \
                -o -name deps -o -name .cache \) -prune \) -o \
            \( -type f \( -name '*.c' -o -name '*.h' -o -name '*.cc' -o -name '*.cp' \
                -o -name '*.cpp' -o -name '*.cxx' -o -name '*.c++' -o -name '*.hh' \
                -o -name '*.hpp' -o -name '*.hxx' -o -name '*.h++' -o -name '*.inc' \
                -o -name '*.inl' -o -name '*.ipp' -o -name '*.tpp' -o -name '*.cu' \
                -o -name '*.cuh' -o -name '*.m' -o -name '*.mm' \) -print0 \) 2>/dev/null
    fi
}

# ---------------------------------------------------------------------------
# Formateo
# ---------------------------------------------------------------------------
formatted_count=0
failed_count=0
changed_count=0

format_one_apply() {
    local file="$1" output
    if output="$("$CF_BIN" -style=file -i -- "$file" 2>&1)"; then
        formatted_count=$((formatted_count + 1))
        ((VERBOSE)) && printf '  %s✓%s %s\n' "$GREEN" "$NC" "${file#"$PROJECT_DIR"/}"
        return 0
    fi
    failed_count=$((failed_count + 1))
    warn "No se pudo formatear: ${file#"$PROJECT_DIR"/}"
    [[ -n "$output" ]] && printf '%s\n' "$output" >&2
    return 1
}

format_one_diff() {
    local file="$1" rel fmt err
    rel="${file#"$PROJECT_DIR"/}"
    fmt="$TMP_DIR/formatted"
    err="$TMP_DIR/error"

    if ! "$CF_BIN" -style=file -- "$file" >"$fmt" 2>"$err"; then
        failed_count=$((failed_count + 1))
        warn "No se pudo formatear: $rel"
        [[ -s "$err" ]] && cat "$err" >&2
        return 1
    fi
    if cmp -s "$file" "$fmt"; then
        ((VERBOSE)) && printf '  %s=%s %s\n' "$GREEN" "$NC" "$rel"
        return 0
    fi

    changed_count=$((changed_count + 1))
    diff -u --label "a/$rel" --label "b/$rel" "$file" "$fmt" || true
    return 0
}

run_format() {
    local mode="$1" file
    local -a files=()

    if [[ -z "$CF_BIN" ]]; then
        warn "clang-format no está disponible; no se puede formatear."
        return 1
    fi

    while IFS= read -r -d '' file; do
        files+=("$file")
    done < <(collect_files "$PROJECT_DIR")

    if ((${#files[@]} == 0)); then
        warn "No se encontraron archivos C/C++ en $PROJECT_DIR."
        return 0
    fi

    info "Archivos fuente encontrados: ${#files[@]}"
    [[ "$mode" == "apply" ]] && info "Formateando en el sitio..."

    for file in "${files[@]}"; do
        if [[ "$mode" == "apply" ]]; then
            format_one_apply "$file"
        else
            format_one_diff "$file"
        fi
    done

    printf '\n'
    if [[ "$mode" == "apply" ]]; then
        ok "Archivos formateados: $formatted_count"
    else
        ok "Archivos con cambios: $changed_count de ${#files[@]}"
    fi
    if ((failed_count > 0)); then
        warn "Archivos con errores: $failed_count"
        return 1
    fi
    return 0
}

# ---------------------------------------------------------------------------
# Programa principal
# ---------------------------------------------------------------------------
CF_BIN=""
STYLE_DUMP=""
PROJECT_DIR=""
TMP_DIR=""
LOCAL_TMP=""

cleanup() {
    [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]] && rm -rf "$TMP_DIR"
    [[ -n "$LOCAL_TMP" && -f "$LOCAL_TMP" ]] && rm -f "$LOCAL_TMP"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

case "$ACTION" in
    "") ;;
    format|diff|config) ;;
    *) die "Acción interna no válida: $ACTION" ;;
esac

detect_clang_format || true

if [[ -z "$CF_BIN" ]]; then
    warn "clang-format no está instalado."
    warn "Se generará el archivo con valores de respaldo, pero no se podrá validar ni formatear."
    warn "Instálalo con:  sudo apt install clang-format   (o el paquete de tu distro)"
    if [[ "$ACTION" == "format" || "$ACTION" == "diff" ]]; then
        die "No se puede usar --$ACTION sin clang-format."
    fi
    ACTION="config"
fi

# Estilo base.
if [[ -n "$BASE_STYLE" ]]; then
    if ! BASE_STYLE="$(canonical_style "$BASE_STYLE")"; then
        die "Estilo desconocido: '$BASE_STYLE'. Válidos: ${STYLES[*]}."
    fi
else
    if ((ASSUME_YES)); then
        BASE_STYLE="Google"
    elif ((INTERACTIVE)); then
        choose_style
    else
        die "Debes indicar un estilo con --style (o usar --yes para Google)."
    fi
fi

# Directorio del proyecto (donde está el Makefile).
if ! PROJECT_DIR="$(resolve_project_dir "${TARGET_DIR:-$PWD}")"; then
    if [[ -n "$TARGET_DIR" ]]; then
        die "No se encontró Makefile en $TARGET_DIR. Indica el directorio correcto con --dir."
    fi
    die "No se encontró ningún Makefile. Usa --dir para indicar el proyecto."
fi

CONFIG_FILE="$PROJECT_DIR/.clang-format"

# Si clang-format está disponible, obtener los valores reales del estilo.
if [[ -n "$CF_BIN" ]]; then
    STYLE_DUMP="$("$CF_BIN" -style="$BASE_STYLE" -dump-config </dev/null 2>/dev/null)" ||
        STYLE_DUMP=""
fi

# Overrides indicados por --set.
for pair in "${SET_PAIRS[@]}"; do
    add_override "${pair%%=*}" "${pair#*=}"
done

printf '\n%s%s %s%s\n' "$BOLD" "$SCRIPT_NAME" "$SCRIPT_VERSION" "$NC"
printf '  Directorio : %s\n' "$PROJECT_DIR"
printf '  Makefile   : %s\n' "$(makefile_path "$PROJECT_DIR" || printf '(no encontrado)')"
printf '  Estilo base: %s\n' "$BASE_STYLE"
[[ -n "$CF_BIN" ]] && printf '  Formateador: %s (%s)\n' "$CF_BIN" "$("$CF_BIN" --version </dev/null 2>/dev/null | head -n1)"

# Personalización interactiva (solo si no se pidió modo desatendido).
if ((INTERACTIVE && !ASSUME_YES)); then
    if ask_yes_no "¿Personalizar valores del estilo?" "n"; then
        customize_style || { info "Entrada cancelada."; exit 1; }
    fi
fi

# Resumen de valores personalizados.
if ((${#OVERRIDE_ORDER[@]} > 0)); then
    printf '\n%sValores personalizados:%s\n' "$BOLD" "$NC"
    for key in "${OVERRIDE_ORDER[@]}"; do
        printf '  %-32s %s\n' "$key:" "${OVERRIDES[$key]}"
    done
fi

# Confirmación de escritura.
if [[ -f "$CONFIG_FILE" ]] && ((!FORCE)); then
    if ((INTERACTIVE && !ASSUME_YES)); then
        printf '\n'
        warn "Ya existe $CONFIG_FILE"
        if ! ask_yes_no "¿Sobrescribirlo? (se guardará una copia)" "s"; then
            info "Operación cancelada."
            exit 0
        fi
    else
        die "Ya existe $CONFIG_FILE. Usa --force para sobrescribirlo (se guardará copia)."
    fi
fi

if ((INTERACTIVE && !ASSUME_YES && !FORCE)); then
    if ! ask_yes_no "¿Escribir $CONFIG_FILE?" "s"; then
        info "Operación cancelada."
        exit 0
    fi
fi

# Escribir y validar en un directorio temporal antes de tocar el proyecto.
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clang-format-setup.XXXXXX")" ||
    die "No se pudo crear un directorio temporal."
TMP_CONFIG="$TMP_DIR/.clang-format"

{
    printf '# Archivo generado por %s v%s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
    printf '# Fecha: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf '# Estilo base: %s\n' "$BASE_STYLE"
    printf -- '---\n'
    printf 'BasedOnStyle: %s\n' "$BASE_STYLE"
    for key in "${OVERRIDE_ORDER[@]}"; do
        printf '%s: %s\n' "$key" "$(yaml_render_value "${OVERRIDES[$key]}")"
    done
} >"$TMP_CONFIG"

if [[ -n "$CF_BIN" ]]; then
    if ! validation_error="$(cd "$TMP_DIR" &&
        "$CF_BIN" -style=file -assume-filename=__probe__.cpp -dump-config </dev/null 2>&1 >/dev/null)"; then
        printf '%s\n' "$validation_error" >&2
        die "La configuración no es válida; no se modificó $CONFIG_FILE."
    fi
fi

BACKUP_FILE=""
if [[ -f "$CONFIG_FILE" ]]; then
    if ((NO_BACKUP)); then
        warn "Sobrescribiendo $CONFIG_FILE sin copia de seguridad (--no-backup)."
    else
        BACKUP_FILE="$CONFIG_FILE.bak.$(date '+%Y%m%d-%H%M%S').$$"
        cp -p -- "$CONFIG_FILE" "$BACKUP_FILE" || die "No se pudo crear la copia de seguridad."
        info "Copia de seguridad: $BACKUP_FILE"
    fi
fi

# Instalación atómica en el mismo sistema de archivos que el proyecto.
LOCAL_TMP="$(mktemp "$PROJECT_DIR/.clang-format.tmp.XXXXXX")" ||
    die "No se pudo crear un archivo temporal en $PROJECT_DIR."
cp -- "$TMP_CONFIG" "$LOCAL_TMP" || die "No se pudo escribir $CONFIG_FILE."
mv -f -- "$LOCAL_TMP" "$CONFIG_FILE" || die "No se pudo escribir $CONFIG_FILE."
LOCAL_TMP=""
ok "Configuración generada: $CONFIG_FILE"

# Acción tras generar.
if [[ "$ACTION" == "config" ]]; then
    printf '\nPuedes formatear más tarde con:\n  %s -style=file -i <archivos>\n' "${CF_BIN:-clang-format}"
    exit 0
fi

if [[ -z "$ACTION" ]]; then
    if ((INTERACTIVE && !ASSUME_YES)); then
        printf '\n%s¿Qué deseas hacer ahora?%s\n' "$BOLD" "$NC"
        printf '  1) Formatear los archivos en el sitio\n'
        printf '  2) Mostrar las diferencias sin modificar\n'
        printf '  3) No formatear\n'
        read -r -p "  Opción [1]: " answer || answer="3"
        case "${answer:-1}" in
            1) ACTION="format" ;;
            2) ACTION="diff" ;;
            *) ACTION="config" ;;
        esac
    else
        ACTION="config"
    fi
fi

case "$ACTION" in
    format) run_format apply ;;
    diff)   run_format diff ;;
    config) info "No se formatearon archivos." ;;
esac
