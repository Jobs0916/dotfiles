#!/usr/bin/env bash
#
# ssh-key-setup.sh
#
# Genera una clave SSH para Git y, opcionalmente, la añade al ssh-agent,
# copia la clave pública al portapapeles y crea un bloque Host en ~/.ssh/config
# para GitHub, GitLab, Bitbucket o un servidor genérico.
#
# Uso rápido (interactivo):
#   ./ssh-key-setup.sh
#
# Uso no interactivo:
#   ./ssh-key-setup.sh --provider github --email yo@example.com \
#       --alias trabajo --no-passphrase --yes
#
#   ./ssh-key-setup.sh --provider gitlab --type rsa --file ~/.ssh/id_rsa_gitlab
#
#   ./ssh-key-setup.sh --list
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
SSH_DIR="$HOME/.ssh"
CONFIG_FILE="$SSH_DIR/config"

# ---------------------------------------------------------------------------
# Valores por defecto
# ---------------------------------------------------------------------------
PROVIDER=""
PROVIDER_GIVEN=0
GIT_HOST=""
ALIAS=""
EMAIL=""
KEY_PATH=""
KEY_PATH_GIVEN=0
KEY_TYPE="ed25519"
PASSPHRASE_MODE="ask" # ask | none
ADD_CONFIG="ask"      # ask | yes | no
ADD_AGENT="ask"       # ask | yes | no
COPY_CLIPBOARD="ask"  # ask | yes | no
ASSUME_YES=0
DRY_RUN=0
FORCE=0
LIST_KEYS=0
CONFIG_ADDED=0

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

Genera una clave SSH para Git y ayuda a configurarla.

Uso:
  $SCRIPT_NAME [opciones]

Opciones:
  -p, --provider github|gitlab|bitbucket|generic
                              Proveedor de Git (por defecto: github)
  -e, --email, --comment TEXTO
                              Email o comentario de la clave
                              (por defecto: git config user.email)
  -a, --alias NOMBRE          Alias de la cuenta. Si no es el nombre por
                              defecto del proveedor, el Host será
                              <proveedor>-<alias> (por defecto: github)
  -H, --host HOST             Hostname del servidor (github.com, gitlab.com,
                              bitbucket.org o uno propio)
  -t, --type ed25519|rsa      Tipo de clave (por defecto: ed25519)
  -f, --file RUTA             Ruta de la clave privada
                              (por defecto: ~/.ssh/id_<tipo>[_<alias>])
      --no-passphrase         Genera la clave sin passphrase
      --config                Añade el bloque Host a ~/.ssh/config
      --no-config             No modifica ~/.ssh/config
      --agent                 Añade la clave al ssh-agent si es posible
      --no-agent              No añade la clave al ssh-agent
      --copy                  Copia la clave pública al portapapeles
      --no-copy               No copia la clave pública
  -y, --yes                   Acepta los valores por defecto y no pregunta
      --dry-run               Muestra lo que haría sin crear ni modificar nada
      --force                 Si la clave ya existe, la guarda como .bak.FECHA
  -l, --list                  Lista las claves públicas existentes
  -h, --help                  Muestra esta ayuda
  -V, --version               Muestra la versión

Ejemplos:
  $SCRIPT_NAME
  $SCRIPT_NAME -p github -e yo@example.com -a trabajo
  $SCRIPT_NAME -p gitlab -t rsa --no-passphrase -y
  $SCRIPT_NAME -p generic -H git.miempresa.com -a trabajo --config

Notas:
  * Sin --no-passphrase, ssh-keygen pedirá la passphrase dos veces.
  * En modo --yes sin terminal, usa --no-passphrase.
  * La clave privada nunca se imprime ni se copia al portapapeles.
EOF
}

# ---------------------------------------------------------------------------
# Proveedores
# ---------------------------------------------------------------------------
provider_default_alias() {
    case "$1" in
        github) printf 'github' ;;
        gitlab) printf 'gitlab' ;;
        bitbucket) printf 'bitbucket' ;;
        generic) printf 'git' ;;
        *) return 1 ;;
    esac
}

provider_default_host() {
    case "$1" in
        github) printf 'github.com' ;;
        gitlab) printf 'gitlab.com' ;;
        bitbucket) printf 'bitbucket.org' ;;
        generic) printf '' ;;
        *) return 1 ;;
    esac
}

provider_label() {
    case "$1" in
        github) printf 'GitHub' ;;
        gitlab) printf 'GitLab' ;;
        bitbucket) printf 'Bitbucket' ;;
        generic) printf 'servidor genérico' ;;
        *) return 1 ;;
    esac
}

provider_keys_url() {
    case "$1" in
        github) printf 'https://github.com/settings/ssh/new' ;;
        gitlab) printf 'https://gitlab.com/-/user_settings/ssh_keys' ;;
        bitbucket) printf 'https://bitbucket.org/account/settings/ssh-keys/' ;;
        generic) printf '' ;;
        *) return 1 ;;
    esac
}

provider_menu() {
    printf '\n¿Dónde vas a usar la clave?\n' >&2
    printf '  1) GitHub\n' >&2
    printf '  2) GitLab\n' >&2
    printf '  3) Bitbucket\n' >&2
    printf '  4) Otro servidor Git\n' >&2
    printf 'Opción [1]: ' >&2

    local answer
    IFS= read -r answer || die "Entrada cancelada."
    case "${answer:-1}" in
        1) PROVIDER="github" ;;
        2) PROVIDER="gitlab" ;;
        3) PROVIDER="bitbucket" ;;
        4) PROVIDER="generic" ;;
        *) die "Opción no válida: $answer" ;;
    esac
}

# ---------------------------------------------------------------------------
# Utilidades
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
        *) printf '%s/%s' "$SSH_DIR" "$path" ;;
    esac
}

dirname_of() {
    local path="$1"
    printf '%s' "${path%/*}"
}

display_path() {
    local path="$1"
    if [[ "$path" == "$HOME"/* ]]; then
        printf '~/%s' "${path#"$HOME"/}"
    else
        printf '%s' "$path"
    fi
}

file_mtime_suffix() {
    date +%Y%m%d-%H%M%S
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

validate_alias() {
    local alias="$1"
    [[ -n "$alias" ]] || die "El alias no puede estar vacío."
    if [[ ! "$alias" =~ ^[A-Za-z0-9._-]+$ ]]; then
        die "Alias no válido: '$alias'. Usa letras, números, punto, guion o guion bajo."
    fi
}

validate_comment() {
    local comment="$1"
    [[ -n "$(trim "$comment")" ]] || die "El email/comentario no puede estar vacío."
    [[ "$comment" != *$'\n'* ]] || die "El email/comentario no puede contener saltos de línea."
}

validate_host() {
    local host="$1"
    [[ -n "$host" ]] || die "El hostname no puede estar vacío."
    if [[ ! "$host" =~ ^[A-Za-z0-9._:-]+$ ]]; then
        die "Hostname no válido: '$host'."
    fi
}

validate_key_type() {
    case "$1" in
        ed25519 | rsa) ;;
        *) die "Tipo de clave no válido: '$1' (usa ed25519 o rsa)." ;;
    esac
}

validate_provider() {
    case "$1" in
        github | gitlab | bitbucket | generic) ;;
        *) die "Proveedor no válido: '$1' (usa github, gitlab, bitbucket o generic)." ;;
    esac
}

agent_available() {
    [[ -n "${SSH_AUTH_SOCK:-}" ]] || return 1
    ssh-add -l >/dev/null 2>&1
    local rc=$?
    # 0: hay claves; 1: el agente funciona pero no tiene claves.
    # 2: no se puede conectar al agente.
    ((rc == 0 || rc == 1))
}

key_exists() {
    local path="$1"
    [[ -e "$path" || -e "$path.pub" ]]
}

backup_existing_key() {
    local path="$1" suffix backup
    suffix="$(file_mtime_suffix)"
    backup="${path}.bak.${suffix}"
    if [[ -e "$path" ]] && ! mv -- "$path" "$backup"; then
        return 1
    fi
    if [[ -e "$path.pub" ]] && ! mv -- "$path.pub" "${backup}.pub"; then
        return 1
    fi
    warn "Clave existente guardada como: $backup"
    return 0
}

ensure_ssh_dir() {
    if [[ -e "$SSH_DIR" && ! -d "$SSH_DIR" ]]; then
        die "$SSH_DIR existe pero no es un directorio."
    fi
    if ((DRY_RUN)); then
        return 0
    fi
    if [[ ! -d "$SSH_DIR" ]]; then
        mkdir -p -- "$SSH_DIR"
        chmod 700 "$SSH_DIR"
    fi
}

host_pattern_for() {
    local provider="$1" alias="$2" host="$3"
    local default_alias
    default_alias="$(provider_default_alias "$provider")"

    if [[ "$alias" == "$default_alias" ]]; then
        printf '%s' "$host"
    else
        printf '%s-%s' "$default_alias" "$alias"
    fi
}

host_block_exists() {
    local pattern="$1"
    [[ -f "$CONFIG_FILE" ]] || return 1

    awk -v wanted="$pattern" '
        tolower($1) == "host" {
            for (i = 2; i <= NF; i++) {
                if (tolower($i) == tolower(wanted)) {
                    found = 1
                }
            }
        }
        END { exit(found ? 0 : 1) }
    ' "$CONFIG_FILE"
}

append_config_block() {
    local pattern="$1" host="$2" identity="$3" alias="$4"
    local suffix backup

    if host_block_exists "$pattern"; then
        warn "Ya existe un bloque 'Host $pattern' en $CONFIG_FILE; no lo modifico."
        return 1
    fi

    if ((DRY_RUN)); then
        printf '\n'
        printf '# >>> %s (%s) >>>\n' "$SCRIPT_NAME" "$alias"
        printf 'Host %s\n' "$pattern"
        printf '  HostName %s\n' "$host"
        printf '  User git\n'
        printf '  IdentityFile "%s"\n' "$identity"
        printf '  IdentitiesOnly yes\n'
        printf '  AddKeysToAgent yes\n'
        printf '# <<< %s (%s) <<<\n' "$SCRIPT_NAME" "$alias"
        return 0
    fi

    if [[ -f "$CONFIG_FILE" ]]; then
        suffix="$(file_mtime_suffix)"
        backup="${CONFIG_FILE}.bak.${suffix}"
        cp -p -- "$CONFIG_FILE" "$backup"
        info "Copia de seguridad: $backup"
    else
        : >"$CONFIG_FILE"
    fi

    if [[ -s "$CONFIG_FILE" ]] && [[ "$(tail -c 1 -- "$CONFIG_FILE" | wc -l)" -eq 0 ]]; then
        printf '\n' >>"$CONFIG_FILE"
    fi

    {
        printf '# >>> %s (%s) >>>\n' "$SCRIPT_NAME" "$alias"
        printf 'Host %s\n' "$pattern"
        printf '  HostName %s\n' "$host"
        printf '  User git\n'
        printf '  IdentityFile "%s"\n' "$identity"
        printf '  IdentitiesOnly yes\n'
        printf '  AddKeysToAgent yes\n'
        printf '# <<< %s (%s) <<<\n' "$SCRIPT_NAME" "$alias"
    } >>"$CONFIG_FILE"

    chmod 600 "$CONFIG_FILE"
    ok "Bloque añadido a $CONFIG_FILE"
}

copy_public_key() {
    local pub="$1"

    if command -v wl-copy >/dev/null 2>&1 && [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
        if wl-copy <"$pub"; then
            ok "Clave pública copiada al portapapeles (Wayland)."
            return 0
        fi
    fi

    if command -v xclip >/dev/null 2>&1 && [[ -n "${DISPLAY:-}" ]]; then
        if timeout 3 xclip -selection clipboard <"$pub" 2>/dev/null; then
            ok "Clave pública copiada al portapapeles (X11)."
            return 0
        fi
    fi

    if command -v pbcopy >/dev/null 2>&1; then
        if pbcopy <"$pub"; then
            ok "Clave pública copiada al portapapeles (macOS)."
            return 0
        fi
    fi

    warn "No se pudo copiar al portapapeles; copia la clave pública manualmente."
    return 1
}

list_keys() {
    local pub
    local -a pubs
    shopt -s nullglob
    pubs=("$SSH_DIR"/*.pub)

    if ((${#pubs[@]} == 0)); then
        info "No hay claves públicas en $SSH_DIR."
        return 0
    fi

    printf '\nClaves públicas en %s:\n\n' "$SSH_DIR"
    for pub in "${pubs[@]}"; do
        printf '%s== %s%s\n' "$BOLD" "$pub" "$NC"
        if ! ssh-keygen -lf "$pub" 2>/dev/null; then
            warn "No se pudo leer la huella de $pub"
        fi
        printf '   %s\n\n' "$(cat "$pub")"
    done

    if [[ -f "$CONFIG_FILE" ]]; then
        printf 'IdentityFile declarados en %s:\n' "$CONFIG_FILE"
        grep -E '^[[:space:]]*IdentityFile[[:space:]]' "$CONFIG_FILE" || true
    fi
}

# ---------------------------------------------------------------------------
# Argumentos
# ---------------------------------------------------------------------------
parse_args() {
    while (($# > 0)); do
        case "$1" in
            -p | --provider)
                (($# >= 2)) || die "Falta el valor para $1"
                PROVIDER="$2"
                PROVIDER_GIVEN=1
                shift 2
                ;;
            -e | --email | --comment)
                (($# >= 2)) || die "Falta el valor para $1"
                EMAIL="$2"
                shift 2
                ;;
            -a | --alias)
                (($# >= 2)) || die "Falta el valor para $1"
                ALIAS="$2"
                shift 2
                ;;
            -H | --host)
                (($# >= 2)) || die "Falta el valor para $1"
                GIT_HOST="$2"
                shift 2
                ;;
            -t | --type)
                (($# >= 2)) || die "Falta el valor para $1"
                KEY_TYPE="$2"
                shift 2
                ;;
            -f | --file)
                (($# >= 2)) || die "Falta el valor para $1"
                KEY_PATH="$2"
                KEY_PATH_GIVEN=1
                shift 2
                ;;
            --no-passphrase)
                PASSPHRASE_MODE="none"
                shift
                ;;
            --passphrase)
                PASSPHRASE_MODE="ask"
                shift
                ;;
            --config)
                ADD_CONFIG="yes"
                shift
                ;;
            --no-config)
                ADD_CONFIG="no"
                shift
                ;;
            --agent)
                ADD_AGENT="yes"
                shift
                ;;
            --no-agent)
                ADD_AGENT="no"
                shift
                ;;
            --copy)
                COPY_CLIPBOARD="yes"
                shift
                ;;
            --no-copy)
                COPY_CLIPBOARD="no"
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
            --force)
                FORCE=1
                shift
                ;;
            -l | --list)
                LIST_KEYS=1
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
            *)
                die "Opción desconocida: $1 (usa --help)"
                ;;
        esac
    done
}

# ---------------------------------------------------------------------------
# Flujo principal
# ---------------------------------------------------------------------------
main() {
    parse_args "$@"

    PROVIDER="${PROVIDER,,}"
    KEY_TYPE="${KEY_TYPE,,}"

    if ((LIST_KEYS)); then
        list_keys
        exit 0
    fi

    command -v ssh-keygen >/dev/null 2>&1 ||
        die "No se encontró ssh-keygen. Instala openssh-client."

    if ((!ASSUME_YES)) && [[ ! -t 0 ]]; then
        die "No hay terminal interactiva. Usa --yes y las opciones necesarias."
    fi

    if ((PROVIDER_GIVEN)); then
        validate_provider "$PROVIDER"
    else
        PROVIDER="github"
        if ((!ASSUME_YES)); then
            provider_menu
        fi
    fi

    if [[ -z "$ALIAS" ]]; then
        local default_alias
        default_alias="$(provider_default_alias "$PROVIDER")"
        if ((ASSUME_YES)); then
            ALIAS="$default_alias"
        else
            ALIAS="$(prompt "Alias de la cuenta" "$default_alias")"
        fi
    fi
    ALIAS="$(trim "$ALIAS")"
    validate_alias "$ALIAS"

    if [[ -z "$GIT_HOST" ]]; then
        local default_host
        default_host="$(provider_default_host "$PROVIDER")"
        if [[ "$PROVIDER" == "generic" ]]; then
            if ((ASSUME_YES)); then
                die "Con --provider generic y --yes indica --host HOSTNAME."
            fi
            GIT_HOST="$(prompt "Hostname del servidor Git" "")"
        elif ((ASSUME_YES)); then
            GIT_HOST="$default_host"
        else
            GIT_HOST="$(prompt "Hostname del servidor" "$default_host")"
        fi
    fi
    GIT_HOST="$(trim "$GIT_HOST")"
    validate_host "$GIT_HOST"

    if [[ -z "$EMAIL" ]]; then
        local default_email
        default_email="$(git config --global user.email 2>/dev/null || true)"
        default_email="$(trim "$default_email")"
        if [[ -z "$default_email" ]]; then
            default_email="$(id -un 2>/dev/null || printf 'user')@$(hostname 2>/dev/null || printf 'localhost')"
        fi

        if ((ASSUME_YES)); then
            EMAIL="$default_email"
        else
            EMAIL="$(prompt "Email o comentario de la clave" "$default_email")"
        fi
    fi
    EMAIL="$(trim "$EMAIL")"
    validate_comment "$EMAIL"

    validate_key_type "$KEY_TYPE"

    if ((!KEY_PATH_GIVEN)); then
        local base_name
        if [[ "$KEY_TYPE" == "rsa" ]]; then
            base_name="id_rsa"
        else
            base_name="id_ed25519"
        fi

        local default_alias_name
        default_alias_name="$(provider_default_alias "$PROVIDER")"

        if [[ "$ALIAS" == "$default_alias_name" && ! -e "$SSH_DIR/$base_name" && ! -e "$SSH_DIR/$base_name.pub" ]]; then
            KEY_PATH="$SSH_DIR/$base_name"
        else
            KEY_PATH="$SSH_DIR/${base_name}_${ALIAS}"
        fi

        if ((!ASSUME_YES)); then
            KEY_PATH="$(expand_path "$(prompt "Ruta de la clave privada" "$(display_path "$KEY_PATH")")")"
        fi
    else
        KEY_PATH="$(expand_path "$KEY_PATH")"
    fi

    if [[ "$KEY_PATH" == *.pub ]]; then
        KEY_PATH="${KEY_PATH%.pub}"
    fi

    [[ "$KEY_PATH" != *$'\n'* && "$KEY_PATH" != *'"'* ]] ||
        die "La ruta de la clave no puede contener saltos de línea ni comillas dobles."

    local replace_existing=0
    while key_exists "$KEY_PATH"; do
        if ((FORCE)); then
            replace_existing=1
            if ((DRY_RUN)); then
                warn "La clave existe; --force la guardaría como .bak.FECHA."
            else
                info "La clave existente se guardará como .bak.FECHA tras generar la nueva."
            fi
            break
        fi

        warn "Ya existe una clave en: $KEY_PATH"
        if ((ASSUME_YES)); then
            die "Elige otra ruta con --file o usa --force para hacer una copia de seguridad."
        fi
        KEY_PATH="$(expand_path "$(prompt "Otra ruta para la clave" "")")"
        while [[ -z "$KEY_PATH" ]]; do
            KEY_PATH="$(expand_path "$(prompt "Otra ruta para la clave" "")")"
        done
    done

    if ((ASSUME_YES && !DRY_RUN)) && [[ "$PASSPHRASE_MODE" == "ask" && ! -t 0 ]]; then
        die "ssh-keygen necesita una terminal para pedir la passphrase. Usa --no-passphrase."
    fi

    local key_dir
    key_dir="$(dirname_of "$KEY_PATH")"
    [[ -n "$key_dir" ]] || die "Ruta de clave no válida: $KEY_PATH"
    ensure_ssh_dir
    if ((!DRY_RUN)) && [[ ! -d "$key_dir" ]]; then
        mkdir -p -- "$key_dir"
        chmod 700 "$key_dir"
    fi

    local generate_path="$KEY_PATH"
    if ((replace_existing)) && ((!DRY_RUN)); then
        generate_path="${KEY_PATH}.new.$$.$RANDOM"
    fi

    if ((!ASSUME_YES)) && [[ "$PASSPHRASE_MODE" == "ask" ]]; then
        if ! confirm "¿Proteger la clave con passphrase?" "s"; then
            PASSPHRASE_MODE="none"
        fi
    fi

    if ((!DRY_RUN)) && [[ "$PASSPHRASE_MODE" == "ask" && ! -t 0 ]]; then
        die "ssh-keygen necesita una terminal para pedir la passphrase. Usa --no-passphrase."
    fi

    local -a keygen_args=(-t "$KEY_TYPE" -f "$generate_path" -C "$EMAIL")
    if [[ "$KEY_TYPE" == "rsa" ]]; then
        keygen_args+=(-b 4096)
    fi
    if [[ "$PASSPHRASE_MODE" == "none" ]]; then
        keygen_args+=(-N "")
    fi

    printf '\n'
    info "Generando clave $KEY_TYPE para $EMAIL"
    info "Ruta final: $KEY_PATH"
    if ((replace_existing)) && ((!DRY_RUN)); then
        info "Ruta temporal: $generate_path"
    fi

    if ((DRY_RUN)); then
        printf 'ssh-keygen'
        printf ' %q' "${keygen_args[@]}"
        printf '\n'
    else
        if ! ssh-keygen "${keygen_args[@]}"; then
            rm -f -- "$generate_path" "$generate_path.pub"
            die "ssh-keygen falló; no se creó la clave."
        fi
        [[ -f "$generate_path" && -f "$generate_path.pub" ]] ||
            die "ssh-keygen no generó los archivos esperados."

        if ((replace_existing)); then
            if ! backup_existing_key "$KEY_PATH"; then
                die "No se pudo guardar la clave anterior; la nueva está en $generate_path"
            fi
            if ! mv -- "$generate_path" "$KEY_PATH" ||
                ! mv -- "$generate_path.pub" "$KEY_PATH.pub"; then
                die "No se pudo mover la clave nueva a $KEY_PATH; revisa $generate_path"
            fi
        fi

        chmod 600 "$KEY_PATH"
        chmod 644 "$KEY_PATH.pub"
        ok "Clave generada."
    fi

    if ((!DRY_RUN)); then
        printf '\n%sHuella:%s\n' "$BOLD" "$NC"
        ssh-keygen -lf "$KEY_PATH.pub"
    fi

    # Bloque Host en ~/.ssh/config
    local host_pattern
    host_pattern="$(host_pattern_for "$PROVIDER" "$ALIAS" "$GIT_HOST")"
    local identity_display
    identity_display="$(display_path "$KEY_PATH")"

    if [[ "$ADD_CONFIG" == "ask" ]]; then
        if ((ASSUME_YES)); then
            ADD_CONFIG="yes"
        else
            if confirm "¿Añadir el bloque 'Host $host_pattern' a ~/.ssh/config?" "s"; then
                ADD_CONFIG="yes"
            else
                ADD_CONFIG="no"
            fi
        fi
    fi

    if [[ "$ADD_CONFIG" == "yes" ]]; then
        if append_config_block "$host_pattern" "$GIT_HOST" "$identity_display" "$ALIAS"; then
            CONFIG_ADDED=1
        else
            warn "No se añadió nada a ~/.ssh/config."
        fi
    fi

    # ssh-agent
    if [[ "$ADD_AGENT" == "ask" ]]; then
        if agent_available; then
            if ((ASSUME_YES)); then
                ADD_AGENT="yes"
            elif confirm "¿Añadir la clave al ssh-agent?" "s"; then
                ADD_AGENT="yes"
            else
                ADD_AGENT="no"
            fi
        else
            ADD_AGENT="no"
            info "No hay un ssh-agent activo en esta terminal."
        fi
    fi

    if [[ "$ADD_AGENT" == "yes" ]]; then
        if agent_available; then
            if ((DRY_RUN)); then
                info "Se ejecutaría: ssh-add $KEY_PATH"
            elif ssh-add "$KEY_PATH"; then
                ok "Clave añadida al ssh-agent."
            else
                warn "No se pudo añadir la clave al ssh-agent."
            fi
        else
            warn "No hay un ssh-agent activo; añádela manualmente:"
            printf '\n  eval "$(ssh-agent -s)"\n  ssh-add %q\n\n' "$KEY_PATH" >&2
        fi
    fi

    # Portapapeles
    if [[ "$COPY_CLIPBOARD" == "ask" ]]; then
        if ((ASSUME_YES)); then
            COPY_CLIPBOARD="yes"
        elif confirm "¿Copiar la clave pública al portapapeles?" "s"; then
            COPY_CLIPBOARD="yes"
        else
            COPY_CLIPBOARD="no"
        fi
    fi

    if [[ "$COPY_CLIPBOARD" == "yes" ]]; then
        if ((DRY_RUN)); then
            info "Se copiaría $KEY_PATH.pub al portapapeles."
        else
            copy_public_key "$KEY_PATH.pub" || true
        fi
    fi

    # Resumen
    printf '\n%sResumen%s\n' "$BOLD" "$NC"
    printf '  Proveedor : %s\n' "$(provider_label "$PROVIDER")"
    printf '  Host SSH  : %s\n' "$host_pattern"
    printf '  Clave priv.: %s\n' "$KEY_PATH"
    printf '  Clave púb. : %s.pub\n' "$KEY_PATH"

    printf '\n%sClave pública:%s\n\n' "$BOLD" "$NC"
    if ((DRY_RUN)); then
        printf '  (se generaría en %s.pub)\n' "$KEY_PATH"
    else
        cat "$KEY_PATH.pub"
    fi

    local keys_url
    keys_url="$(provider_keys_url "$PROVIDER")"
    if [[ -n "$keys_url" ]]; then
        printf '\nAñade la clave en %s:\n  %s\n' "$(provider_label "$PROVIDER")" "$keys_url"
    fi

    printf '\nPrueba la conexión:\n  ssh -T git@%s\n' "$host_pattern"
    if ((CONFIG_ADDED == 0)); then
        printf '\nSin bloque nuevo en ~/.ssh/config, prueba con:\n  ssh -i %q -T git@%s\n' "$KEY_PATH" "$GIT_HOST"
        printf '\nNota: si usas el alias %s, añade el bloque Host %s a ~/.ssh/config.\n' "$ALIAS" "$host_pattern"
    fi
    printf '\nPara clonar con esta cuenta:\n  git clone git@%s:USUARIO/REPO.git\n' "$host_pattern"
    if [[ "$PASSPHRASE_MODE" == "none" ]]; then
        if ((DRY_RUN)); then
            printf '\nAviso: la clave se crearía sin passphrase. Protégela con permisos 600.\n'
        else
            printf '\nAviso: la clave se creó sin passphrase. Protégela con permisos 600.\n'
        fi
    fi

    printf '\n'
    ok "Proceso completado."
}

main "$@"
