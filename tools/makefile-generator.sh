#!/usr/bin/env bash
#
# makefile-generator.sh
#
# Genera un Makefile para un proyecto C, un proyecto NASM puro o un proyecto
# mixto NASM + C. Los valores por defecto compilan para 32 bits. La variante C
# sigue la estructura del Makefile de referencia del directorio tools.
#
# Uso rápido (interactivo):
#   ./makefile-generator.sh
#
# Uso no interactivo:
#   ./makefile-generator.sh --type c --project demo --dir ./mi-proyecto
#   ./makefile-generator.sh --type asm --project demo --dir ./mi-proyecto
#   ./makefile-generator.sh --type mixed --project demo --dir ./mi-proyecto
#
# Ver el resultado sin escribir:
#   ./makefile-generator.sh --type asm --stdout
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

# ---------------------------------------------------------------------------
# Estado
# ---------------------------------------------------------------------------
TYPE=""
PROJECT_NAME="main"
OUTPUT_DIR="."
FORCE=0
STDOUT=0
NO_BACKUP=0
TMP_FILE=""

cleanup() {
    if [[ -n "$TMP_FILE" && -f "$TMP_FILE" ]]; then
        rm -f -- "$TMP_FILE"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
    cat <<EOF
${BOLD}$SCRIPT_NAME $SCRIPT_VERSION${NC}
Genera un Makefile para C, NASM puro o NASM + C.
Los valores por defecto compilan para 32 bits.

${BOLD}USO${NC}
  $SCRIPT_NAME [TIPO] [OPCIONES]

${BOLD}TIPOS${NC}
  c, cc, reference     Proyecto C de 32 bits. Sigue el Makefile de referencia.
  asm, nasm            Proyecto NASM de 32 bits. Punto de entrada _start.
  mixed, mix, asm-c    Proyecto NASM + C de 32 bits. Enlaza con CC y libc.

  Si no indicas tipo y hay terminal, se muestra un menú.
  Si no indicas tipo y no hay terminal, se usa c.

${BOLD}OPCIONES${NC}
  -t, --type TIPO        Tipo de Makefile.
  -p, --project NOMBRE   Nombre del ejecutable. Por defecto: main.
  -d, --dir DIRECTORIO   Directorio donde escribir Makefile. Por defecto: .
  -f, --force            Sobrescribir un Makefile existente.
      --no-backup        No guardar copia al sobrescribir.
      --stdout           Escribir el Makefile en stdout y no crear archivos.
  -l, --list             Mostrar los tipos disponibles y salir.
  -V, --version          Mostrar la versión y salir.
  -h, --help             Mostrar esta ayuda.

${BOLD}TARGETS GENERADOS${NC}
  make run             Compila, ejecuta y vigila los fuentes con entr.
  make run-once        Compila y ejecuta una vez.
  make clean           Elimina build.

${BOLD}ESTRUCTURA ESPERADA${NC}
  C:       src/*.c y src/lib/*/*.c
  NASM:    src/*.asm y src/lib/*/*.asm
  Mixto:   ambas rutas. Los objetos se separan en build/obj/c y build/obj/asm.

${BOLD}REQUISITOS${NC}
  make, entr y el compilador de cada variante.
  Para C de 32 bits en un host de 64 bits, instala gcc-multilib y libc6-dev-i386.

${BOLD}EJEMPLOS${NC}
  $SCRIPT_NAME --type c --project calculadora --dir ./calculadora
  $SCRIPT_NAME -t asm -p hola -d ./hola
  $SCRIPT_NAME -t mixed -p demo -d ./demo --force
  $SCRIPT_NAME -t asm --stdout | less
EOF
}

list_types() {
    cat <<'EOF'
c       Makefile C (variante de referencia)
asm     Makefile solo NASM
mixed   Makefile NASM + C
EOF
}

normalize_type() {
    case "${1,,}" in
        c | cc | ref | reference | c-only) printf 'c\n' ;;
        asm | nasm | assembly | asm-only) printf 'asm\n' ;;
        mixed | mix | asm-c | c-asm | 'asm+c') printf 'mixed\n' ;;
        *) return 1 ;;
    esac
}

choose_type() {
    if [[ ! -t 0 || ! -t 1 ]]; then
        printf 'c\n'
        return 0
    fi

    printf '%s\n' "${BOLD}¿Qué Makefile quieres generar?${NC}" >&2
    printf '  1) C (variante de referencia)\n' >&2
    printf '  2) NASM puro\n' >&2
    printf '  3) NASM + C\n' >&2

    local answer
    read -r -p "  Opción [1-3]: " answer || return 1
    case "$answer" in
        1 | c | C) printf 'c\n' ;;
        2 | asm | nasm | ASM) printf 'asm\n' ;;
        3 | mixed | mix | MIX) printf 'mixed\n' ;;
        *) return 1 ;;
    esac
}

# ---------------------------------------------------------------------------
# Plantillas
#
# Las líneas de receta llevan @@TAB@@ para usar una tabulación real sin
# depender de la indentación del script. El marcador se sustituye al final.
# ---------------------------------------------------------------------------

template_c() {
    cat <<'MAKEFILE'
MAKEFLAGS += --no-print-directory

CC       ?= cc
CFLAGS   ?= -m32 -std=c99 -Wall -Wextra -Werror -Wpedantic
CPPFLAGS ?=
LDFLAGS  ?= -m32
LDLIBS   ?=

PROJECT_NAME := __PROJECT_NAME__

SRC_DIR  := src
OBJ_DIR  := build/obj
BIN_DIR  := build/bin
TARGET   := $(BIN_DIR)/$(PROJECT_NAME)

SRCS     := $(wildcard $(SRC_DIR)/*.c) $(wildcard $(SRC_DIR)/lib/*/*.c)
OBJS     := $(patsubst $(SRC_DIR)/%.c,$(OBJ_DIR)/%.o,$(SRCS))
DEPS     := $(OBJS:.o=.d)

all: $(TARGET)

$(TARGET): $(OBJS)
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(CC) $(LDFLAGS) $^ $(LDLIBS) -o $@

$(OBJ_DIR)/%.o: $(SRC_DIR)/%.c
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -MP -c $< -o $@

run:
@@TAB@@@command -v entr >/dev/null 2>&1 || { echo "Error: entr no está instalado." >&2; exit 1; }
@@TAB@@@( find $(SRC_DIR) -type f \( -name '*.c' -o -name '*.h' -o -name '*.asm' -o -name '*.inc' \) -print; printf '%s\n' Makefile ) | entr -cr $(MAKE) --no-print-directory run-once

run-once: $(TARGET)
@@TAB@@@./$(TARGET)

clean:
@@TAB@@$(RM) -r build

-include $(DEPS)

.PHONY: all run run-once clean
MAKEFILE
}

template_asm() {
    cat <<'MAKEFILE'
# Proyecto NASM puro para 32 bits. El punto de entrada debe ser _start.
MAKEFLAGS += --no-print-directory

# make define AS=as; esta asignación directa permite usar NASM.
AS       := nasm
ASFLAGS  ?= -f elf32 -g -F dwarf
LD       ?= ld
LDFLAGS  ?= -m elf_i386
LDLIBS   ?=

PROJECT_NAME := __PROJECT_NAME__

SRC_DIR  := src
OBJ_DIR  := build/obj
BIN_DIR  := build/bin
TARGET   := $(BIN_DIR)/$(PROJECT_NAME)

SRCS     := $(wildcard $(SRC_DIR)/*.asm) $(wildcard $(SRC_DIR)/lib/*/*.asm)
OBJS     := $(patsubst $(SRC_DIR)/%.asm,$(OBJ_DIR)/%.o,$(SRCS))
DEPS     := $(OBJS:.o=.d)

all: $(TARGET)

$(TARGET): $(OBJS)
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(LD) $(LDFLAGS) $^ $(LDLIBS) -o $@

$(OBJ_DIR)/%.o: $(SRC_DIR)/%.asm
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(AS) $(ASFLAGS) -MD $(@:.o=.d) -o $@ $<

run:
@@TAB@@@command -v entr >/dev/null 2>&1 || { echo "Error: entr no está instalado." >&2; exit 1; }
@@TAB@@@( find $(SRC_DIR) -type f \( -name '*.c' -o -name '*.h' -o -name '*.asm' -o -name '*.inc' \) -print; printf '%s\n' Makefile ) | entr -cr $(MAKE) --no-print-directory run-once

run-once: $(TARGET)
@@TAB@@@./$(TARGET)

clean:
@@TAB@@$(RM) -r build

-include $(DEPS)

.PHONY: all run run-once clean
MAKEFILE
}

template_mixed() {
    cat <<'MAKEFILE'
# Proyecto NASM + C para 32 bits. Las funciones ASM se enlazan con CC y la libc.
MAKEFLAGS += --no-print-directory

CC       ?= cc
CFLAGS   ?= -m32 -std=c99 -Wall -Wextra -Werror -Wpedantic
CPPFLAGS ?=
# make define AS=as; esta asignación directa permite usar NASM.
AS       := nasm
ASFLAGS  ?= -f elf32 -g -F dwarf
LDFLAGS  ?= -m32
LDLIBS   ?=

PROJECT_NAME := __PROJECT_NAME__

SRC_DIR  := src
OBJ_DIR  := build/obj
C_OBJ_DIR   := $(OBJ_DIR)/c
ASM_OBJ_DIR := $(OBJ_DIR)/asm
BIN_DIR  := build/bin
TARGET   := $(BIN_DIR)/$(PROJECT_NAME)

C_SRCS   := $(wildcard $(SRC_DIR)/*.c) $(wildcard $(SRC_DIR)/lib/*/*.c)
ASM_SRCS := $(wildcard $(SRC_DIR)/*.asm) $(wildcard $(SRC_DIR)/lib/*/*.asm)
C_OBJS   := $(patsubst $(SRC_DIR)/%.c,$(C_OBJ_DIR)/%.o,$(C_SRCS))
ASM_OBJS := $(patsubst $(SRC_DIR)/%.asm,$(ASM_OBJ_DIR)/%.o,$(ASM_SRCS))
OBJS     := $(C_OBJS) $(ASM_OBJS)
DEPS     := $(OBJS:.o=.d)

all: $(TARGET)

$(TARGET): $(OBJS)
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(CC) $(LDFLAGS) $^ $(LDLIBS) -o $@

$(C_OBJ_DIR)/%.o: $(SRC_DIR)/%.c
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -MP -c $< -o $@

$(ASM_OBJ_DIR)/%.o: $(SRC_DIR)/%.asm
@@TAB@@@mkdir -p $(@D)
@@TAB@@$(AS) $(ASFLAGS) -MD $(@:.o=.d) -o $@ $<

run:
@@TAB@@@command -v entr >/dev/null 2>&1 || { echo "Error: entr no está instalado." >&2; exit 1; }
@@TAB@@@( find $(SRC_DIR) -type f \( -name '*.c' -o -name '*.h' -o -name '*.asm' -o -name '*.inc' \) -print; printf '%s\n' Makefile ) | entr -cr $(MAKE) --no-print-directory run-once

run-once: $(TARGET)
@@TAB@@@./$(TARGET)

clean:
@@TAB@@$(RM) -r build

-include $(DEPS)

.PHONY: all run run-once clean
MAKEFILE
}

render() {
    {
        case "$TYPE" in
            c) template_c ;;
            asm) template_asm ;;
            mixed) template_mixed ;;
            *) die "Tipo desconocido: $TYPE" ;;
        esac
    } | sed \
        -e "s/__PROJECT_NAME__/$PROJECT_NAME/g" \
        -e $'s/^@@TAB@@/\t/'
}

# ---------------------------------------------------------------------------
# Escritura
# ---------------------------------------------------------------------------
backup_existing() {
    local target="$1"
    local backup
    backup="$(mktemp "${target}.bak.XXXXXX")" || return 1
    cp -p -- "$target" "$backup" || {
        rm -f -- "$backup"
        return 1
    }
    printf '%s\n' "$backup"
}

write_makefile() {
    local target="$OUTPUT_DIR/Makefile"
    local overwrite=0

    if [[ -e "$target" ]]; then
        if ((FORCE)); then
            overwrite=1
        elif [[ -t 0 && -t 1 ]]; then
            printf '%s\n' "${YELLOW}Ya existe $target.${NC}" >&2
            local answer
            read -r -p "  ¿Sobrescribir? [s/N]: " answer || return 1
            case "${answer,,}" in
                s | si | sí | y | yes) overwrite=1 ;;
                *) info "No se escribió nada."; return 0 ;;
            esac
        else
            die "$target ya existe. Usa --force para sobrescribirlo."
        fi
    fi

    if [[ ! -d "$OUTPUT_DIR" ]]; then
        mkdir -p -- "$OUTPUT_DIR" || die "No se pudo crear $OUTPUT_DIR."
    fi
    if [[ ! -w "$OUTPUT_DIR" ]]; then
        die "No hay permiso de escritura en $OUTPUT_DIR."
    fi

    TMP_FILE="$(mktemp "$OUTPUT_DIR/.Makefile.XXXXXX")" || die "No se pudo crear el archivo temporal."
    if ! render >"$TMP_FILE"; then
        die "No se pudo generar el contenido."
    fi

    if grep -q '@@TAB@@' "$TMP_FILE"; then
        die "La plantilla dejó un marcador de tabulación sin sustituir."
    fi

    chmod 644 "$TMP_FILE" || die "No se pudo ajustar el permiso del archivo temporal."

    if ((overwrite && !NO_BACKUP)); then
        local backup
        if backup="$(backup_existing "$target")"; then
            ok "Copia de seguridad: $backup"
        else
            warn "No se pudo guardar la copia de seguridad."
        fi
    fi

    mv -f -- "$TMP_FILE" "$target" || die "No se pudo escribir $target."
    TMP_FILE=""
    ok "Makefile generado: $target (tipo: $TYPE, proyecto: $PROJECT_NAME)"
}

# ---------------------------------------------------------------------------
# Argumentos
# ---------------------------------------------------------------------------
while (($# > 0)); do
    case "$1" in
        -t | --type)
            (($# >= 2)) || die "Falta el valor de $1."
            TYPE="$2"
            shift 2
            ;;
        -p | --project)
            (($# >= 2)) || die "Falta el valor de $1."
            PROJECT_NAME="$2"
            shift 2
            ;;
        -d | --dir)
            (($# >= 2)) || die "Falta el valor de $1."
            OUTPUT_DIR="$2"
            shift 2
            ;;
        -f | --force) FORCE=1; shift ;;
        --no-backup) NO_BACKUP=1; shift ;;
        --stdout) STDOUT=1; shift ;;
        -l | --list) list_types; exit 0 ;;
        -V | --version)
            printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
            exit 0
            ;;
        -h | --help) usage; exit 0 ;;
        --)
            shift
            break
            ;;
        -*)
            die "Opción desconocida: $1. Usa --help."
            ;;
        *)
            [[ -z "$TYPE" ]] || die "Tipo duplicado: $1."
            TYPE="$1"
            shift
            ;;
    esac
done

if [[ -z "$TYPE" ]]; then
    TYPE="$(choose_type)" || die "Selección cancelada."
fi

NORMALIZED_TYPE="$(normalize_type "$TYPE")" ||
    die "Tipo no válido: '$TYPE'. Usa --list."
TYPE="$NORMALIZED_TYPE"
[[ "$PROJECT_NAME" =~ ^[A-Za-z0-9._-]+$ ]] ||
    die "Nombre de proyecto no válido: '$PROJECT_NAME'. Usa letras, números, punto, guion o guion bajo."
[[ -n "$OUTPUT_DIR" ]] || die "El directorio de salida no puede estar vacío."

if ((STDOUT)); then
    render
    exit 0
fi

write_makefile
