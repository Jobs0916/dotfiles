#!/usr/bin/env bash
#
# cron-manager.sh
#
# Gestiona los cronjobs del usuario desde la terminal sin editar el crontab
# a mano: lista, añade, edita, elimina, activa/desactiva y guarda copias de
# seguridad.
#
# Los trabajos gestionados llevan una marca al final de la línea, por ejemplo:
#
#   0 2 * * * /home/dark/bin/backup.sh # cron-manager:id=cm-...;name=backup;enabled=1
#
# Las líneas sin esa marca (comentarios, variables de entorno y cronjobs
# creados a mano) se conservan intactas.
#
# Uso rápido (interactivo):
#   ./cron-manager.sh
#
# Uso no interactivo:
#   ./cron-manager.sh add --schedule "0 2 * * *" \
#       --command "/home/dark/bin/backup.sh" --name "backup diario"
#
#   ./cron-manager.sh disable cm-20261108-1234
#   ./cron-manager.sh remove cm-20261108-1234 --yes
#
# Probar sin tocar el crontab real:
#   ./cron-manager.sh --file /tmp/crontab-prueba list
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
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/cron-manager"
BACKUP_DIR="$STATE_DIR/backups"

# ---------------------------------------------------------------------------
# Estado global
# ---------------------------------------------------------------------------
CRONTAB_FILE=""
CRON_USER=""
COMMAND=""
POSITIONAL=()
ASSUME_YES=0
DRY_RUN=0
LIST_ALL=0
RAW=0
OPT_SCHEDULE=""
OPT_COMMAND=""
OPT_NAME=""
OPT_DISABLED=0
OPT_ENABLE=0
OPT_DISABLE=0
CRONTAB_CMD=()
LINES=()
MANAGED_INDICES=()
declare -A MANAGED_IDS=()
declare -A MANAGED_NAMES=()
declare -A MANAGED_ENABLED=()
declare -A MANAGED_JOBS=()

# ---------------------------------------------------------------------------
# Colores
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

info() { printf '%s[INFO]%s  %s\n' "$BLUE" "$NC" "$*"; }
ok() { printf '%s[ OK ]%s  %s\n' "$GREEN" "$NC" "$*"; }
warn() { printf '%s[AVISO]%s %s\n' "$YELLOW" "$NC" "$*" >&2; }
die() {
    printf '%s[ERROR]%s %s\n' "$RED" "$NC" "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
$SCRIPT_NAME v$SCRIPT_VERSION

Gestiona los cronjobs del usuario con IDs estables y copias de seguridad.

Uso:
  $SCRIPT_NAME [comando] [opciones]

Comandos:
  list, ls                 Lista los cronjobs gestionados (por defecto)
  list --all               Muestra el crontab completo, gestionado o no
  list --raw               Muestra el crontab tal cual
  add, new                 Añade un cronjob
  adopt NÚMERO             Convierte una línea libre en un cronjob gestionado
  edit ID                  Edita un cronjob
  remove, rm, delete ID    Elimina un cronjob
  enable ID                Activa un cronjob desactivado
  disable ID               Desactiva un cronjob sin eliminarlo
  show ID                  Muestra los detalles de un cronjob
  backup                   Guarda una copia del crontab actual
  list-backups, backups    Lista las copias de seguridad
  restore [archivo|número] Restaura una copia (por defecto, la última)
  export [archivo]         Exporta el crontab a stdout o a un archivo
  status, doctor           Muestra el estado del crontab y del servicio cron
  raw, cat                 Equivale a list --raw

Opciones de trabajos:
  -s, --schedule EXPRESIÓN  Programación cron: "0 2 * * *" o "@daily"
  -c, --command COMANDO     Comando a ejecutar
  -n, --name NOMBRE         Nombre descriptivo del trabajo
      --disabled            Crear el trabajo desactivado (add)
      --enable              Activar el trabajo (edit)
      --disable             Desactivar el trabajo (edit)
  -y, --yes                 No pedir confirmación
      --dry-run             Mostrar los cambios sin aplicarlos

Opciones de backend:
  -f, --file ARCHIVO        Gestionar un archivo de crontab en vez del real
  -u, --user USUARIO        Gestionar el crontab de otro usuario (root)
  -h, --help                Muestra esta ayuda
  -V, --version             Muestra la versión

Ejemplos:
  $SCRIPT_NAME
  $SCRIPT_NAME list
  $SCRIPT_NAME add -s "0 2 * * *" -c "/home/dark/bin/backup.sh" -n "backup diario"
  $SCRIPT_NAME add -s "@reboot" -c "/home/dark/bin/arranque.sh" --disabled
  $SCRIPT_NAME edit cm-20261108-1234 --schedule "30 3 * * 1-5"
  $SCRIPT_NAME disable cm-20261108-1234
  $SCRIPT_NAME remove cm-20261108-1234 --yes
  $SCRIPT_NAME backup
  $SCRIPT_NAME restore latest
  $SCRIPT_NAME --file ./crontab-prueba add -s "@daily" -c "echo hola" -y

Notas:
  * Los IDs pueden abreviarse si el prefijo es único.
  * Cada modificación crea una copia en:
      $BACKUP_DIR
  * En modo --file no se necesita el comando crontab.
  * Sin --yes, las operaciones destructivas piden confirmación.
EOF
}

# ---------------------------------------------------------------------------
# Utilidades generales
# ---------------------------------------------------------------------------
trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

expand_path() {
    local path="$1"
    case "$path" in
        "~") printf '%s' "$HOME" ;;
        "~/"*) printf '%s/%s' "$HOME" "${path#\~/}" ;;
        /*) printf '%s' "$path" ;;
        *) printf '%s/%s' "$PWD" "$path" ;;
    esac
}

require_tty() {
    [[ -t 0 ]] || die "Esta operación necesita una terminal interactiva; usa --yes y las opciones necesarias."
}

TMP_FILES=()
cleanup_temps() {
    if ((${#TMP_FILES[@]})); then
        rm -f -- "${TMP_FILES[@]}"
    fi
}
trap cleanup_temps EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

new_temp() {
    local dir="${1:-${TMPDIR:-/tmp}}" path
    path="$(mktemp "$dir/cron-manager.XXXXXX")" || die "No se pudo crear un archivo temporal."
    TMP_FILES+=("$path")
    printf '%s' "$path"
}

prompt() {
    local label="$1" default="${2:-}" answer
    if [[ -n "$default" ]]; then
        printf '%s [%s]: ' "$label" "$default" >&2
    else
        printf '%s: ' "$label" >&2
    fi
    IFS= read -r answer || die "Entrada cancelada."
    printf '%s' "${answer:-$default}"
}

confirm() {
    local question="$1" default="${2:-s}" answer
    printf '%s [%s]: ' "$question" "$default" >&2
    IFS= read -r answer || return 1
    answer="${answer:-$default}"
    case "${answer,,}" in
        s | si | sí | y | yes) return 0 ;;
        *) return 1 ;;
    esac
}

is_tty() { [[ -t 0 ]]; }

# ---------------------------------------------------------------------------
# Validaciones de trabajos
# ---------------------------------------------------------------------------
validate_name() {
    local name="$1"
    [[ -n "$(trim "$name")" ]] || die "El nombre no puede estar vacío."
    [[ "$name" != *$'\n'* ]] || die "El nombre no puede contener saltos de línea."
    [[ "$name" != *';'* ]] || die "El nombre no puede contener ';'."
    [[ "$name" != *'#'* ]] || die "El nombre no puede contener '#'."
}

validate_command() {
    local command="$1"
    [[ -n "$(trim "$command")" ]] || die "El comando no puede estar vacío."
    [[ "$command" != *$'\n'* ]] || die "El comando no puede contener saltos de línea."
}

validate_schedule() {
    local schedule="$1"
    [[ -n "$(trim "$schedule")" ]] || die "La programación no puede estar vacía."
    [[ "$schedule" != *$'\n'* ]] || die "La programación no puede contener saltos de línea."
    [[ "$schedule" != *'#'* ]] || die "La programación no puede contener '#'."

    if [[ "$schedule" =~ ^@(reboot|yearly|annually|monthly|weekly|daily|midnight|hourly)$ ]]; then
        return 0
    fi

    local -a fields
    read -r -a fields <<<"$schedule"
    if ((${#fields[@]} != 5)); then
        die "La programación debe tener 5 campos o ser @reboot, @daily, @hourly, etc."
    fi
}

default_name() {
    local command="$1" first
    first="${command%%[[:space:]]*}"
    first="${first##*/}"
    first="${first//;/_}"
    first="${first//#/_}"
    first="$(trim "$first")"
    [[ -n "$first" ]] || first="job"
    printf '%.60s' "$first"
}

# ---------------------------------------------------------------------------
# Formato y análisis de líneas gestionadas
# ---------------------------------------------------------------------------
format_job_line() {
    local job="$1" id="$2" name="$3" enabled="$4"
    local line="${job} # cron-manager:id=${id};name=${name};enabled=${enabled}"
    if ((enabled)); then
        printf '%s' "$line"
    else
        printf '# %s' "$line"
    fi
}

split_job() {
    local job
    job="$(trim "$1")"
    JOB_SCHEDULE=""
    JOB_COMMAND=""

    if [[ "$job" =~ ^(@[^[:space:]]+)[[:space:]]+(.+)$ ]]; then
        JOB_SCHEDULE="${BASH_REMATCH[1]}"
        JOB_COMMAND="${BASH_REMATCH[2]}"
        return 0
    fi

    if [[ "$job" =~ ^([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]+(.+)$ ]]; then
        JOB_SCHEDULE="${BASH_REMATCH[1]} ${BASH_REMATCH[2]} ${BASH_REMATCH[3]} ${BASH_REMATCH[4]} ${BASH_REMATCH[5]}"
        JOB_COMMAND="${BASH_REMATCH[6]}"
        return 0
    fi

    return 1
}

looks_like_cron_job() {
    split_job "$1" >/dev/null 2>&1
}

# Analiza una línea. Si es gestionada, deja el resultado en P_* y devuelve 0.
parse_managed_line() {
    local line="$1" candidate prefix=0
    P_MATCH=0
    P_LINE="$line"
    P_JOB=""
    P_ID=""
    P_NAME=""
    P_ENABLED=1
    P_DISABLED=0
    P_META_ENABLED=1

    if [[ "$line" == "# "* ]]; then
        candidate="${line:2}"
        prefix=1
    else
        candidate="$line"
    fi

    if [[ "$candidate" =~ ^(.+)[[:space:]]+#[[:space:]]*cron-manager:id=([^;]+)\;name=([^;]*)\;enabled=([01])[[:space:]]*$ ]]; then
        # Guardar las capturas antes de llamar a funciones que usan regex:
        # BASH_REMATCH se sobrescribe en split_job.
        local job id name meta_enabled
        job="${BASH_REMATCH[1]}"
        id="${BASH_REMATCH[2]}"
        name="${BASH_REMATCH[3]}"
        meta_enabled="${BASH_REMATCH[4]}"
        job="$(trim "$job")"
        id="$(trim "$id")"
        name="$(trim "$name")"
        [[ -n "$job" && -n "$id" ]] || return 1
        looks_like_cron_job "$job" || return 1

        P_MATCH=1
        P_JOB="$job"
        P_ID="$id"
        P_NAME="$name"
        P_META_ENABLED="$meta_enabled"
        P_DISABLED="$prefix"
        P_ENABLED=$((1 - prefix))
        return 0
    fi

    return 1
}

scan_managed() {
    MANAGED_INDICES=()
    MANAGED_IDS=()
    MANAGED_NAMES=()
    MANAGED_ENABLED=()
    MANAGED_JOBS=()

    local i
    for i in "${!LINES[@]}"; do
        if parse_managed_line "${LINES[$i]}"; then
            MANAGED_INDICES+=("$i")
            MANAGED_IDS[$i]="$P_ID"
            MANAGED_NAMES[$i]="$P_NAME"
            MANAGED_ENABLED[$i]="$P_ENABLED"
            MANAGED_JOBS[$i]="$P_JOB"
        fi
    done
}

is_managed_index() {
    local wanted="$1" idx
    for idx in "${MANAGED_INDICES[@]}"; do
        [[ "$idx" == "$wanted" ]] && return 0
    done
    return 1
}

resolve_index() {
    local wanted
    wanted="$(trim "${1:-}")"
    [[ -n "$wanted" ]] || die "Falta el ID del trabajo. Usa 'list' para verlos."

    scan_managed
    local idx exact="" matches=()
    for idx in "${MANAGED_INDICES[@]}"; do
        local id="${MANAGED_IDS[$idx]}"
        if [[ "$id" == "$wanted" ]]; then
            exact="$idx"
            break
        fi
        if [[ "$id" == "$wanted"* || "$id" == *"$wanted" ]]; then
            matches+=("$idx")
        fi
    done

    if [[ -n "$exact" ]]; then
        printf '%s' "$exact"
        return 0
    fi

    if ((${#matches[@]} == 1)); then
        printf '%s' "${matches[0]}"
        return 0
    fi
    if ((${#matches[@]} > 1)); then
        die "El ID '$wanted' es ambiguo; coincide con varios trabajos."
    fi
    die "No existe un trabajo con ID '$wanted'."
}

generate_id() {
    local id
    scan_managed
    while :; do
        id="cm-$(date +%Y%m%d%H%M%S)-$RANDOM"
        local exists=0 idx
        for idx in "${MANAGED_INDICES[@]}"; do
            [[ "${MANAGED_IDS[$idx]}" == "$id" ]] && {
                exists=1
                break
            }
        done
        ((exists)) || {
            printf '%s' "$id"
            return 0
        }
    done
}

# ---------------------------------------------------------------------------
# Backend: crontab real o archivo
# ---------------------------------------------------------------------------
build_backend() {
    if [[ -n "$CRONTAB_FILE" && -n "$CRON_USER" ]]; then
        die "--file y --user no se pueden usar a la vez."
    fi

    if [[ -n "$CRONTAB_FILE" ]]; then
        CRONTAB_FILE="$(expand_path "$CRONTAB_FILE")"
        [[ -e "$CRONTAB_FILE" && ! -f "$CRONTAB_FILE" ]] && die "$CRONTAB_FILE no es un archivo."
        return 0
    fi

    command -v crontab >/dev/null 2>&1 || die "No se encontró el comando crontab."

    if [[ -n "$CRON_USER" ]]; then
        local current
        current="$(id -un 2>/dev/null || true)"
        if [[ "$CRON_USER" != "$current" && ${EUID:-0} -ne 0 ]]; then
            die "Solo root puede gestionar el crontab de otro usuario."
        fi
        if [[ "$CRON_USER" == "$current" ]]; then
            CRON_USER=""
        fi
    fi

    CRONTAB_CMD=(crontab)
    [[ -n "$CRON_USER" ]] && CRONTAB_CMD+=(-u "$CRON_USER")
    return 0
}

backend_label() {
    if [[ -n "$CRONTAB_FILE" ]]; then
        printf 'archivo %s' "$CRONTAB_FILE"
    else
        printf 'usuario %s' "${CRON_USER:-$(id -un 2>/dev/null || printf 'actual')}"
    fi
}

read_crontab() {
    if [[ -n "$CRONTAB_FILE" ]]; then
        if [[ -f "$CRONTAB_FILE" ]]; then
            cat -- "$CRONTAB_FILE" || die "No se pudo leer $CRONTAB_FILE."
        fi
        return 0
    fi

    local output rc
    output="$(LC_ALL=C "${CRONTAB_CMD[@]}" -l 2>&1)"
    rc=$?
    if ((rc == 0)); then
        [[ -n "$output" ]] && printf '%s\n' "$output"
        return 0
    fi

    if [[ "$output" == *"no crontab for"* || "$output" == *"No crontab for"* ]]; then
        return 0
    fi

    die "No se pudo leer el crontab: $output"
}

load_lines() {
    LINES=()
    local line
    while IFS= read -r line; do
        LINES+=("$line")
    done < <(read_crontab)
}

install_crontab() {
    local src="$1"
    if [[ -n "$CRONTAB_FILE" ]]; then
        local dir tmp
        dir="$(dirname "$CRONTAB_FILE")"
        [[ -d "$dir" ]] || die "El directorio $dir no existe."
        tmp="$(new_temp "$dir")"
        if ! cp -- "$src" "$tmp"; then
            rm -f -- "$tmp"
            die "No se pudo preparar la instalación."
        fi
        chmod 600 "$tmp"
        if ! mv -- "$tmp" "$CRONTAB_FILE"; then
            rm -f -- "$tmp"
            die "No se pudo escribir $CRONTAB_FILE."
        fi
    else
        LC_ALL=C "${CRONTAB_CMD[@]}" "$src" || die "crontab rechazó la configuración."
    fi
}

backup_current() {
    if ((DRY_RUN)); then
        return 1
    fi

    mkdir -p -- "$BACKUP_DIR" || die "No se pudo crear $BACKUP_DIR."
    chmod 700 -- "$STATE_DIR" "$BACKUP_DIR" 2>/dev/null || true

    local prefix="crontab"
    if [[ -n "$CRONTAB_FILE" ]]; then
        prefix="file-$(basename "$CRONTAB_FILE" | tr -c 'A-Za-z0-9._-' '_')"
    fi

    local path
    path="$(mktemp "$BACKUP_DIR/${prefix}-$(date +%Y%m%d-%H%M%S)-XXXXXX.txt")" ||
        die "No se pudo crear la copia de seguridad."
    read_crontab >"$path" || {
        rm -f -- "$path"
        die "No se pudo leer el crontab para la copia."
    }
    chmod 600 -- "$path"
    printf '%s' "$path"
}

validate_managed_lines() {
    local i line
    for i in "${!LINES[@]}"; do
        line="${LINES[$i]}"
        if parse_managed_line "$line"; then
            split_job "$P_JOB" || die "Trabajo gestionado con formato inválido en la línea $((i + 1))."
            validate_schedule "$JOB_SCHEDULE"
            validate_command "$JOB_COMMAND"
            validate_name "$P_NAME"
        fi
    done
}

save_crontab() {
    local reason="${1:-cambio}"
    local tmp current proposed

    tmp="$(new_temp)"
    : >"$tmp"
    local line
    for line in "${LINES[@]}"; do
        printf '%s\n' "$line" >>"$tmp"
    done

    validate_managed_lines

    if ((DRY_RUN)); then
        current="$(new_temp)"
        proposed="$(new_temp)"
        read_crontab >"$current"
        cp -- "$tmp" "$proposed"

        info "Vista previa ($reason); no se aplica nada:"
        if command -v diff >/dev/null 2>&1; then
            diff -u --label "crontab actual" --label "crontab propuesto" "$current" "$proposed" || true
        else
            sed 's/^/  /' "$tmp"
        fi

        rm -f -- "$tmp" "$current" "$proposed"
        return 0
    fi

    local backup
    backup="$(backup_current)" || {
        rm -f -- "$tmp"
        die "No se pudo crear la copia de seguridad; no se modifica el crontab."
    }
    info "Copia de seguridad: $backup"

    if ! install_crontab "$tmp"; then
        rm -f -- "$tmp"
        die "No se pudo instalar el crontab; se conserva la copia $backup."
    fi

    rm -f -- "$tmp"
    ok "Crontab actualizado."
}

collect_backups() {
    BACKUP_FILES=()
    [[ -d "$BACKUP_DIR" ]] || return 0
    local path
    while IFS= read -r path; do
        BACKUP_FILES+=("$path")
    done < <(find "$BACKUP_DIR" -maxdepth 1 -type f -name '*.txt' -printf '%T@ %p\n' 2>/dev/null | sort -rn | cut -d' ' -f2-)
}

# ---------------------------------------------------------------------------
# Comandos
# ---------------------------------------------------------------------------
cmd_list() {
    if ((RAW)); then
        cmd_raw
        return 0
    fi

    scan_managed
    local managed=${#MANAGED_INDICES[@]}

    if ((LIST_ALL)); then
        printf 'Crontab completo (%s):\n\n' "$(backend_label)"
        local i
        for i in "${!LINES[@]}"; do
            if parse_managed_line "${LINES[$i]}"; then
                printf '%4d [gestionado] [%s] %s\n' "$((i + 1))" \
                    "$([[ "$P_ENABLED" == "1" ]] && printf 'activo' || printf 'inactivo')" "$P_ID"
            else
                printf '%4d [libre] %s\n' "$((i + 1))" "${LINES[$i]}"
            fi
        done
        return 0
    fi

    if ((managed == 0)); then
        info "No hay trabajos gestionados todavía."
    else
        printf 'Trabajos gestionados (%d):\n\n' "$managed"
        local idx id name enabled
        for idx in "${MANAGED_INDICES[@]}"; do
            id="${MANAGED_IDS[$idx]}"
            name="${MANAGED_NAMES[$idx]}"
            enabled="${MANAGED_ENABLED[$idx]}"
            split_job "${MANAGED_JOBS[$idx]}" || continue
            printf '%s%s%s [%s] %s\n' "$BOLD" "$id" "$NC" \
                "$([[ "$enabled" == "1" ]] && printf 'activo' || printf 'inactivo')" \
                "${name:-(sin nombre)}"
            printf '  programación: %s\n' "$JOB_SCHEDULE"
            printf '  comando     : %s\n' "$JOB_COMMAND"
        done
    fi

    local unmanaged=0 i line
    for i in "${!LINES[@]}"; do
        is_managed_index "$i" && continue
        line="$(trim "${LINES[$i]}")"
        [[ -z "$line" || "${line:0:1}" == "#" ]] && continue
        unmanaged=$((unmanaged + 1))
    done

    if ((unmanaged > 0)); then
        info "$unmanaged línea(s) sin gestionar. Usa 'list --all' para verlas."
    fi
}

cmd_raw() {
    local content
    content="$(read_crontab)"
    if [[ -z "$content" ]]; then
        info "El crontab está vacío."
        return 0
    fi
    printf '%s\n' "$content"
}

cmd_adopt() {
    ((${#POSITIONAL[@]} == 1)) || die "Uso: adopt NÚMERO [--name NOMBRE]."
    local number="${POSITIONAL[0]}"
    [[ "$number" =~ ^[0-9]+$ ]] || die "El número de línea debe ser un entero (mira 'list --all')."
    local idx=$((number - 1))
    ((idx >= 0 && idx < ${#LINES[@]})) || die "Número de línea fuera de rango."

    local line
    line="$(trim "${LINES[$idx]}")"
    [[ -n "$line" ]] || die "La línea $number está vacía."
    [[ "${line:0:1}" != "#" ]] || die "La línea $number es un comentario; no se puede adoptar."
    if parse_managed_line "$line"; then
        die "La línea $number ya está gestionada ($P_ID)."
    fi
    split_job "$line" || die "La línea $number no parece un cronjob válido."
    validate_schedule "$JOB_SCHEDULE"
    validate_command "$JOB_COMMAND"

    local name="$OPT_NAME"
    if [[ -z "$name" ]]; then
        name="$(default_name "$JOB_COMMAND")"
        if is_tty && ((!ASSUME_YES)); then
            name="$(prompt "Nombre del trabajo" "$name")"
        fi
    fi
    name="$(trim "$name")"
    validate_name "$name"

    local id
    id="$(generate_id)"
    LINES[$idx]="$(format_job_line "$line" "$id" "$name" 1)"
    save_crontab "adoptar línea $number como $id"

    if ((DRY_RUN)); then
        info "Vista previa sin aplicar: se adoptaría $id (${name})."
    else
        ok "Línea adoptada: $id (${name})"
    fi
}

cmd_show() {
    ((${#POSITIONAL[@]} == 1)) || die "Uso: show ID."
    local idx
    idx="$(resolve_index "${POSITIONAL[0]}")"
    parse_managed_line "${LINES[$idx]}" || die "No se pudo analizar el trabajo."
    split_job "$P_JOB" || die "Trabajo con formato inválido."

    printf 'ID          : %s\n' "$P_ID"
    printf 'Nombre      : %s\n' "${P_NAME:-(sin nombre)}"
    printf 'Estado      : %s\n' "$([[ "$P_ENABLED" == "1" ]] && printf 'activo' || printf 'inactivo')"
    printf 'Programación: %s\n' "$JOB_SCHEDULE"
    printf 'Comando     : %s\n' "$JOB_COMMAND"
    printf 'Línea       : %s\n' "$P_LINE"
}

cmd_add() {
    ((${#POSITIONAL[@]} == 0)) || die "El comando add no acepta argumentos posicionales."

    local schedule="$OPT_SCHEDULE"
    local command="$OPT_COMMAND"
    local name="$OPT_NAME"
    local enabled=1

    if ((OPT_ENABLE && (OPT_DISABLED || OPT_DISABLE))); then
        die "--enable y --disable/--disabled no se pueden usar a la vez."
    fi
    ((OPT_DISABLED || OPT_DISABLE)) && enabled=0

    if [[ -z "$schedule" ]]; then
        if is_tty && ((!ASSUME_YES)); then
            while [[ -z "$(trim "$schedule")" ]]; do
                schedule="$(prompt "Programación (5 campos o @daily)" "0 2 * * *")"
            done
        else
            die "Falta --schedule (por ejemplo: \"0 2 * * *\")."
        fi
    fi

    if [[ -z "$command" ]]; then
        if is_tty && ((!ASSUME_YES)); then
            while [[ -z "$(trim "$command")" ]]; do
                command="$(prompt "Comando" "")"
            done
        else
            die "Falta --command."
        fi
    fi

    if [[ -z "$name" ]]; then
        name="$(default_name "$command")"
        if is_tty && ((!ASSUME_YES)); then
            name="$(prompt "Nombre del trabajo" "$name")"
        fi
    fi

    schedule="$(trim "$schedule")"
    command="$(trim "$command")"
    name="$(trim "$name")"
    validate_schedule "$schedule"
    validate_command "$command"
    validate_name "$name"

    if is_tty && ((!ASSUME_YES)) && ((!OPT_DISABLED && !OPT_DISABLE && !OPT_ENABLE)); then
        if confirm "¿Crear el trabajo desactivado?" "n"; then
            enabled=0
        fi
    fi

    local id
    id="$(generate_id)"
    local job="${schedule} ${command}"
    LINES+=("$(format_job_line "$job" "$id" "$name" "$enabled")")

    save_crontab "añadir $id"
    if ((DRY_RUN)); then
        info "Vista previa sin aplicar: se añadiría $id (${name})."
    else
        ok "Trabajo añadido: $id (${name})"
    fi
}

cmd_edit() {
    ((${#POSITIONAL[@]} == 1)) || die "Uso: edit ID [opciones]."
    local idx
    idx="$(resolve_index "${POSITIONAL[0]}")"
    parse_managed_line "${LINES[$idx]}" || die "No se pudo analizar el trabajo."
    split_job "$P_JOB" || die "Trabajo con formato inválido."

    local id="$P_ID"
    local old_schedule="$JOB_SCHEDULE"
    local old_command="$JOB_COMMAND"
    local old_name="$P_NAME"
    local old_enabled="$P_ENABLED"

    local schedule="${OPT_SCHEDULE:-$old_schedule}"
    local command="${OPT_COMMAND:-$old_command}"
    local name="${OPT_NAME:-$old_name}"
    local enabled="$old_enabled"

    if ((OPT_ENABLE && (OPT_DISABLE || OPT_DISABLED))); then
        die "--enable y --disable/--disabled no se pueden usar a la vez."
    fi
    ((OPT_ENABLE)) && enabled=1
    ((OPT_DISABLE || OPT_DISABLED)) && enabled=0

    local has_options=0
    [[ -n "$OPT_SCHEDULE" ]] && has_options=1
    [[ -n "$OPT_COMMAND" ]] && has_options=1
    [[ -n "$OPT_NAME" ]] && has_options=1
    ((OPT_ENABLE || OPT_DISABLE || OPT_DISABLED)) && has_options=1

    if ((!has_options)); then
        if is_tty && ((!ASSUME_YES)); then
            schedule="$(prompt "Programación" "$old_schedule")"
            command="$(prompt "Comando" "$old_command")"
            name="$(prompt "Nombre" "$old_name")"
            if confirm "¿Activo?" "$([[ "$old_enabled" == "1" ]] && printf 's' || printf 'n')"; then
                enabled=1
            else
                enabled=0
            fi
        elif ((ASSUME_YES)); then
            info "Sin cambios."
            return 0
        else
            die "Indica al menos una opción (--schedule, --command, --name, --enable o --disable)."
        fi
    fi

    schedule="$(trim "$schedule")"
    command="$(trim "$command")"
    name="$(trim "$name")"
    validate_schedule "$schedule"
    validate_command "$command"
    validate_name "$name"

    if [[ "$schedule" == "$old_schedule" && "$command" == "$old_command" &&
        "$name" == "$old_name" && "$enabled" == "$old_enabled" ]]; then
        info "Sin cambios."
        return 0
    fi

    LINES[$idx]="$(format_job_line "${schedule} ${command}" "$id" "$name" "$enabled")"
    save_crontab "editar $id"
    if ((DRY_RUN)); then
        info "Vista previa sin aplicar: se actualizaría $id (${name})."
    else
        ok "Trabajo actualizado: $id (${name})"
    fi
}

cmd_remove() {
    ((${#POSITIONAL[@]} == 1)) || die "Uso: remove ID [--yes]."
    local idx
    idx="$(resolve_index "${POSITIONAL[0]}")"
    parse_managed_line "${LINES[$idx]}" || die "No se pudo analizar el trabajo."
    split_job "$P_JOB" || die "Trabajo con formato inválido."
    local id="$P_ID"

    if ((!ASSUME_YES)); then
        require_tty
        printf 'Se eliminará: %s (%s)\n' "$id" "${P_NAME:-(sin nombre)}"
        printf '  %s %s\n' "$JOB_SCHEDULE" "$JOB_COMMAND"
        confirm "¿Eliminar el trabajo?" "n" || {
            info "Cancelado."
            return 0
        }
    fi

    unset "LINES[$idx]"
    if ((${#LINES[@]})); then
        LINES=("${LINES[@]}")
    else
        LINES=()
    fi
    save_crontab "eliminar $id"
    if ((DRY_RUN)); then
        info "Vista previa sin aplicar: se eliminaría $id."
    else
        ok "Trabajo eliminado: $id"
    fi
}

cmd_toggle() {
    local target="$1"
    ((${#POSITIONAL[@]} == 1)) || die "Uso: $COMMAND ID."
    local idx
    idx="$(resolve_index "${POSITIONAL[0]}")"
    parse_managed_line "${LINES[$idx]}" || die "No se pudo analizar el trabajo."
    local id="$P_ID"

    if [[ "$P_ENABLED" == "$target" ]]; then
        if [[ "$target" == "1" ]]; then
            info "El trabajo ya está activo."
        else
            info "El trabajo ya está desactivado."
        fi
        return 0
    fi

    LINES[$idx]="$(format_job_line "$P_JOB" "$id" "$P_NAME" "$target")"
    save_crontab "$([[ "$target" == "1" ]] && printf 'activar' || printf 'desactivar') $id"
    if ((DRY_RUN)); then
        info "Vista previa sin aplicar: se cambiaría el estado de $id."
    elif [[ "$target" == "1" ]]; then
        ok "Trabajo activado: $id"
    else
        ok "Trabajo desactivado: $id"
    fi
}

cmd_backup() {
    if ((DRY_RUN)); then
        info "Se crearía una copia en $BACKUP_DIR."
        return 0
    fi
    local path
    path="$(backup_current)" || die "No se pudo crear la copia."
    ok "Copia creada: $path"
}

cmd_list_backups() {
    collect_backups
    if ((${#BACKUP_FILES[@]} == 0)); then
        info "No hay copias de seguridad en $BACKUP_DIR."
        return 0
    fi

    printf 'Copias de seguridad en %s:\n\n' "$BACKUP_DIR"
    local i path
    for i in "${!BACKUP_FILES[@]}"; do
        path="${BACKUP_FILES[$i]}"
        printf '%2d) %s\n' "$((i + 1))" "$(basename "$path")"
        printf '    %s (%s bytes)\n' "$(stat -c '%y' "$path" 2>/dev/null || printf 'fecha desconocida')" \
            "$(stat -c '%s' "$path" 2>/dev/null || printf '?')"
    done
}

cmd_restore() {
    ((${#POSITIONAL[@]} <= 1)) || die "Uso: restore [archivo|número|latest]."
    local selector="${POSITIONAL[0]:-latest}" path=""

    if [[ "$selector" == "latest" ]]; then
        collect_backups
        ((${#BACKUP_FILES[@]} > 0)) || die "No hay copias de seguridad."
        path="${BACKUP_FILES[0]}"
    elif [[ "$selector" =~ ^[0-9]+$ ]]; then
        collect_backups
        local idx=$((selector - 1))
        ((idx >= 0 && idx < ${#BACKUP_FILES[@]})) || die "Número de copia fuera de rango."
        path="${BACKUP_FILES[$idx]}"
    else
        path="$(expand_path "$selector")"
    fi

    [[ -f "$path" ]] || die "No existe la copia: $path"

    if ((!ASSUME_YES)); then
        require_tty
        printf 'Se restaurará: %s\n' "$path"
        confirm "¿Sobrescribir el crontab actual?" "n" || {
            info "Cancelado."
            return 0
        }
    fi

    if ((DRY_RUN)); then
        info "Vista previa de la restauración; no se aplica nada:"
        sed 's/^/  /' "$path"
        return 0
    fi

    local backup
    backup="$(backup_current)" || die "No se pudo guardar el crontab actual."
    info "Copia del crontab actual: $backup"

    install_crontab "$path"
    ok "Restaurado: $path"
}

cmd_export() {
    ((${#POSITIONAL[@]} <= 1)) || die "Uso: export [archivo]."
    local out="${POSITIONAL[0]:-}"

    if [[ -z "$out" || "$out" == "-" ]]; then
        read_crontab
        return 0
    fi

    out="$(expand_path "$out")"
    local dir
    dir="$(dirname "$out")"
    [[ -d "$dir" ]] || die "El directorio $dir no existe."

    local tmp
    tmp="$(new_temp "$dir")"
    read_crontab >"$tmp" || {
        rm -f -- "$tmp"
        die "No se pudo exportar el crontab."
    }
    chmod 600 -- "$tmp"
    mv -- "$tmp" "$out" || die "No se pudo escribir $out."
    ok "Crontab exportado a: $out"
}

cron_service_status() {
    if command -v systemctl >/dev/null 2>&1; then
        if systemctl is-active --quiet cron 2>/dev/null; then
            printf 'activo (cron)'
            return 0
        fi
        if systemctl is-active --quiet crond 2>/dev/null; then
            printf 'activo (crond)'
            return 0
        fi
        printf 'inactivo/desconocido'
        return 0
    fi
    if command -v pgrep >/dev/null 2>&1 && pgrep -x cron >/dev/null 2>&1; then
        printf 'activo (proceso cron)'
        return 0
    fi
    printf 'desconocido'
}

cmd_status() {
    scan_managed
    local managed=${#MANAGED_INDICES[@]}
    local unmanaged=0 i line

    for i in "${!LINES[@]}"; do
        is_managed_index "$i" && continue
        line="$(trim "${LINES[$i]}")"
        [[ -z "$line" || "${line:0:1}" == "#" ]] && continue
        unmanaged=$((unmanaged + 1))
    done

    printf 'Backend        : %s\n' "$(backend_label)"
    printf 'Servicio cron  : %s\n' "$(cron_service_status)"
    printf 'Gestionados    : %d\n' "$managed"
    printf 'Sin gestionar  : %d línea(s)\n' "$unmanaged"
    printf 'Copias         : %s\n' "$BACKUP_DIR"
}

# ---------------------------------------------------------------------------
# Argumentos
# ---------------------------------------------------------------------------
parse_args() {
    while (($# > 0)); do
        case "$1" in
            -f | --file)
                (($# >= 2)) || die "Falta el valor para $1."
                CRONTAB_FILE="$2"
                [[ -n "$CRONTAB_FILE" ]] || die "La ruta de --file no puede estar vacía."
                shift 2
                ;;
            -u | --user)
                (($# >= 2)) || die "Falta el valor para $1."
                CRON_USER="$2"
                [[ -n "$CRON_USER" ]] || die "El usuario de --user no puede estar vacío."
                shift 2
                ;;
            -s | --schedule)
                (($# >= 2)) || die "Falta el valor para $1."
                OPT_SCHEDULE="$2"
                shift 2
                ;;
            -c | --command)
                (($# >= 2)) || die "Falta el valor para $1."
                OPT_COMMAND="$2"
                shift 2
                ;;
            -n | --name)
                (($# >= 2)) || die "Falta el valor para $1."
                OPT_NAME="$2"
                shift 2
                ;;
            --disabled)
                OPT_DISABLED=1
                shift
                ;;
            --enable)
                OPT_ENABLE=1
                shift
                ;;
            --disable)
                OPT_DISABLE=1
                shift
                ;;
            -y | --yes)
                ASSUME_YES=1
                shift
                ;;
            --dry-run)
                DRY_RUN=1
                shift
                ;;
            --all)
                LIST_ALL=1
                shift
                ;;
            --raw)
                RAW=1
                shift
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            -V | --version)
                printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
                exit 0
                ;;
            --)
                shift
                while (($# > 0)); do
                    if [[ -z "$COMMAND" ]]; then
                        COMMAND="$1"
                    else
                        POSITIONAL+=("$1")
                    fi
                    shift
                done
                ;;
            -*)
                die "Opción desconocida: $1 (usa --help)."
                ;;
            *)
                if [[ -z "$COMMAND" ]]; then
                    COMMAND="$1"
                else
                    POSITIONAL+=("$1")
                fi
                shift
                ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Principal
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    [[ -n "$COMMAND" ]] || COMMAND="list"
    case "${COMMAND,,}" in
        list | ls) COMMAND="list" ;;
        add | new) COMMAND="add" ;;
        adopt) COMMAND="adopt" ;;
        edit) COMMAND="edit" ;;
        remove | rm | delete) COMMAND="remove" ;;
        enable) COMMAND="enable" ;;
        disable) COMMAND="disable" ;;
        show) COMMAND="show" ;;
        backup) COMMAND="backup" ;;
        list-backups | backups) COMMAND="list-backups" ;;
        restore) COMMAND="restore" ;;
        export) COMMAND="export" ;;
        status | doctor) COMMAND="status" ;;
        raw | cat) COMMAND="raw" ;;
        help | -h | --help)
            usage
            exit 0
            ;;
        version | -V | --version)
            printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
            exit 0
            ;;
        *)
            die "Comando desconocido: $COMMAND (usa --help)."
            ;;
    esac

    # list-backups solo lee el directorio de copias; no necesita crontab.
    if [[ "$COMMAND" != "list-backups" ]]; then
        build_backend
    fi

    case "$COMMAND" in
        list)
            ((${#POSITIONAL[@]} == 0)) || die "El comando list no acepta argumentos."
            load_lines
            cmd_list
            ;;
        add)
            load_lines
            cmd_add
            ;;
        adopt)
            load_lines
            cmd_adopt
            ;;
        edit)
            load_lines
            cmd_edit
            ;;
        remove)
            load_lines
            cmd_remove
            ;;
        enable)
            load_lines
            cmd_toggle 1
            ;;
        disable)
            load_lines
            cmd_toggle 0
            ;;
        show)
            load_lines
            cmd_show
            ;;
        backup)
            ((${#POSITIONAL[@]} == 0)) || die "El comando backup no acepta argumentos."
            cmd_backup
            ;;
        list-backups)
            ((${#POSITIONAL[@]} == 0)) || die "El comando list-backups no acepta argumentos."
            cmd_list_backups
            ;;
        restore)
            cmd_restore
            ;;
        export)
            cmd_export
            ;;
        status)
            ((${#POSITIONAL[@]} == 0)) || die "El comando status no acepta argumentos."
            load_lines
            cmd_status
            ;;
        raw)
            ((${#POSITIONAL[@]} == 0)) || die "El comando raw no acepta argumentos."
            cmd_raw
            ;;
    esac
}

main "$@"
