#!/usr/bin/env bash
# =============================================================================
# audit-ksud.sh — Vérifie la compatibilité ksud <-> driver KernelSU-Next
#
# Usage :
#   ./audit-ksud.sh <DRIVER_DIR> <KSUD_SRC_DIR> [KSUD_BIN]
#
#   DRIVER_DIR    : racine du checkout kernel (contient drivers/kernelsu/)
#   KSUD_SRC_DIR  : racine du checkout ksud (contient userspace/ksud/)
#   KSUD_BIN      : (optionnel) binaire ksud compilé à inspecter
#
# Sortie :
#   audit-ksud-report.txt  (rapport complet)
#   code de sortie 0 = COMPATIBLE, 1 = RISQUÉ, 2 = INCOMPATIBLE, 3 = erreur
# =============================================================================

set -u
set -o pipefail

# ----- Paramètres -------------------------------------------------------------
DRIVER_DIR="${1:-}"
KSUD_SRC_DIR="${2:-}"
KSUD_BIN="${3:-}"

REPORT="${REPORT:-audit-ksud-report.txt}"
: > "$REPORT"

# ----- Helpers ----------------------------------------------------------------
log()   { echo -e "$*" | tee -a "$REPORT"; }
h1()    { log ""; log "================================================================"; log "== $*"; log "================================================================"; }
h2()    { log ""; log "--- $* ---"; }
ok()    { log "  [OK]   $*"; }
warn()  { log "  [WARN] $*"; }
fail()  { log "  [FAIL] $*"; }
info()  { log "  [INFO] $*"; }

# ----- Vérifs préalables ------------------------------------------------------
h1 "AUDIT ksud <-> driver KernelSU-Next"
log "Date      : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
log "Hôte      : $(uname -a)"
log "Driver    : ${DRIVER_DIR:-<non fourni>}"
log "Ksud src  : ${KSUD_SRC_DIR:-<non fourni>}"
log "Ksud bin  : ${KSUD_BIN:-<non fourni>}"

EXIT_CODE=0

if [[ -z "$DRIVER_DIR" || ! -d "$DRIVER_DIR" ]]; then
  fail "DRIVER_DIR invalide ou absent : $DRIVER_DIR"
  exit 3
fi
if [[ ! -d "$DRIVER_DIR/drivers/kernelsu" ]]; then
  fail "drivers/kernelsu/ introuvable dans $DRIVER_DIR"
  exit 3
fi

# =============================================================================
# SECTION 1 — Contexte driver
# =============================================================================
h1 "1. CONTEXTE DRIVER"

DRIVER_DESCRIBE="$(cd "$DRIVER_DIR" && git describe --tags --always --dirty 2>/dev/null || echo 'n/a')"
DRIVER_COMMIT="$(cd "$DRIVER_DIR" && git rev-parse HEAD 2>/dev/null || echo 'n/a')"
DRIVER_BRANCH="$(cd "$DRIVER_DIR" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo 'n/a')"
info "describe : $DRIVER_DESCRIBE"
info "commit   : $DRIVER_COMMIT"
info "branche  : $DRIVER_BRANCH"

# =============================================================================
# SECTION 2 — UAPI côté driver
# =============================================================================
h1 "2. UAPI — CÔTÉ DRIVER"

DRIVER_UAPI_FILE=""
DRIVER_UAPI_VALUE=""
for cand in \
  "$DRIVER_DIR/drivers/kernelsu/include/uapi.h" \
  "$DRIVER_DIR/drivers/kernelsu/uapi.h" \
  "$DRIVER_DIR/drivers/kernelsu/supercall/internal.h" \
  "$DRIVER_DIR/drivers/kernelsu/supercall/supercall.h" ; do
  if [[ -f "$cand" ]] && grep -qE 'KSU_UAPI_VERSION|UAPI_VERSION' "$cand"; then
    DRIVER_UAPI_FILE="$cand"
    DRIVER_UAPI_VALUE="$(grep -hoE 'KSU_UAPI_VERSION[[:space:]]+[0-9]+|UAPI_VERSION[[:space:]]+[0-9]+' "$cand" | head -1 | grep -oE '[0-9]+')"
    break
  fi
done

if [[ -n "$DRIVER_UAPI_VALUE" ]]; then
  ok "UAPI driver = $DRIVER_UAPI_VALUE  (source: ${DRIVER_UAPI_FILE#$DRIVER_DIR/})"
else
  warn "Constante UAPI driver non trouvée dans les emplacements connus"
  h2 "Recherche étendue dans drivers/kernelsu/"
  grep -rnE 'KSU_UAPI_VERSION|UAPI_VERSION' "$DRIVER_DIR/drivers/kernelsu" 2>/dev/null | head -20 | tee -a "$REPORT"
fi

# =============================================================================
# SECTION 3 — Verbes de boot attendus par le driver
# =============================================================================
h1 "3. VERBES DE BOOT — CONTRAT DRIVER"

DRIVER_BOOT_VERBS=()
# Cherche dans ksud_integration.c et ksud_boot.* les verbes injectés dans init.rc
if [[ -f "$DRIVER_DIR/drivers/kernelsu/runtime/ksud_integration.c" ]]; then
  # Extrait les "KSUD_PATH " xxx" dans la chaîne KERNEL_SU_RC
  mapfile -t DRIVER_BOOT_VERBS < <(
    grep -oE 'KSUD_PATH "[^"]+"|/data/adb/ksud [a-z-]+' \
      "$DRIVER_DIR/drivers/kernelsu/runtime/ksud_integration.c" \
      | grep -oE '"[a-z-]+"$| [a-z-]+$' \
      | tr -d '" ' | sort -u
  )
fi

if [[ ${#DRIVER_BOOT_VERBS[@]} -eq 0 ]]; then
  # Fallback : on sait que le driver attend ces 3 verbes (contrat historique)
  DRIVER_BOOT_VERBS=(post-fs-data services boot-completed)
  warn "Verbes non extraits du source, fallback sur le contrat historique"
fi

h2 "Verbes attendus par le driver"
for v in "${DRIVER_BOOT_VERBS[@]}"; do
  info "  - $v"
done

# =============================================================================
# SECTION 4 — Contexte ksud (source)
# =============================================================================
h1 "4. CONTEXTE KSUD (SOURCE)"

if [[ -z "$KSUD_SRC_DIR" || ! -d "$KSUD_SRC_DIR/userspace/ksud" ]]; then
  fail "Ksud source invalide : $KSUD_SRC_DIR/userspace/ksud introuvable"
  KSUD_OK=0
else
  KSUD_OK=1
  KSUD_DESCRIBE="$(cd "$KSUD_SRC_DIR" && git describe --tags --always --dirty 2>/dev/null || echo 'n/a')"
  KSUD_COMMIT="$(cd "$KSUD_SRC_DIR" && git rev-parse HEAD 2>/dev/null || echo 'n/a')"
  KSUD_BRANCH="$(cd "$KSUD_SRC_DIR" && git rev-parse --abbrev-ref HEAD 2>/dev/null || echo 'n/a')"
  info "describe : $KSUD_DESCRIBE"
  info "commit   : $KSUD_COMMIT"
  info "branche  : $KSUD_BRANCH"
fi

# =============================================================================
# SECTION 5 — UAPI côté ksud
# =============================================================================
h1 "5. UAPI — CÔTÉ KSUD"

KSUD_UAPI_VALUE=""
if [[ $KSUD_OK -eq 1 ]]; then
  KSUD_UAPI_FILE=""
  for cand in \
    "$KSUD_SRC_DIR/userspace/ksud/src/uapi.rs" \
    "$KSUD_SRC_DIR/userspace/ksud/src/uapi/mod.rs" \
    "$KSUD_SRC_DIR/userspace/ksud/src/defs.rs" ; do
    if [[ -f "$cand" ]] && grep -qE 'UAPI_VERSION|uapi_version' "$cand"; then
      KSUD_UAPI_FILE="$cand"
      KSUD_UAPI_VALUE="$(grep -hoE 'UAPI_VERSION[[:space:]]*[:=][[:space:]]*[0-9]+|uapi_version[[:space:]]*[:=][[:space:]]*[0-9]+' "$cand" | head -1 | grep -oE '[0-9]+')"
      break
    fi
  done

  if [[ -z "$KSUD_UAPI_VALUE" ]]; then
    # Recherche étendue
    hit="$(grep -rnE 'UAPI_VERSION|uapi_version' "$KSUD_SRC_DIR/userspace/ksud/src" 2>/dev/null | head -5)"
    if [[ -n "$hit" ]]; then
      log "$hit"
      KSUD_UAPI_VALUE="$(echo "$hit" | head -1 | grep -oE '[0-9]+' | head -1)"
    fi
  fi

  if [[ -n "$KSUD_UAPI_VALUE" ]]; then
    ok "UAPI ksud = $KSUD_UAPI_VALUE  (source: ${KSUD_UAPI_FILE#$KSUD_SRC_DIR/})"
  else
    warn "Constante UAPI ksud non trouvée dans le source"
  fi
fi

# =============================================================================
# SECTION 6 — Comparaison UAPI
# =============================================================================
h1 "6. COMPARAISON UAPI"

if [[ -n "$DRIVER_UAPI_VALUE" && -n "$KSUD_UAPI_VALUE" ]]; then
  if [[ "$DRIVER_UAPI_VALUE" == "$KSUD_UAPI_VALUE" ]]; then
    ok "UAPI MATCH : driver=$DRIVER_UAPI_VALUE ksud=$KSUD_UAPI_VALUE"
  else
    fail "UAPI MISMATCH : driver=$DRIVER_UAPI_VALUE ksud=$KSUD_UAPI_VALUE"
    EXIT_CODE=2
  fi
elif [[ -n "$DRIVER_UAPI_VALUE" && -z "$KSUD_UAPI_VALUE" ]]; then
  warn "UAPI ksud indéterminée — impossible de comparer"
  [[ $EXIT_CODE -lt 1 ]] && EXIT_CODE=1
else
  warn "Comparaison UAPI impossible (valeurs manquantes)"
  [[ $EXIT_CODE -lt 1 ]] && EXIT_CODE=1
fi

# =============================================================================
# SECTION 7 — Verbes de boot reconnus par ksud (binaire ou source)
# =============================================================================
h1 "7. VERBES DE BOOT — RECONNUS PAR KSUD"

KSUD_VERBS_FOUND=0
KSUD_VERBS_MISSING=0
KSUD_VERBS_SRC=()

# Priorité 1 : binaire compilé (strings)
if [[ -n "$KSUD_BIN" && -f "$KSUD_BIN" ]]; then
  h2 "Inspection binaire : ${KSUD_BIN##*/}"
  for v in "${DRIVER_BOOT_VERBS[@]}"; do
    if strings "$KSUD_BIN" | grep -qxF "$v"; then
      ok "verbe présent dans le binaire : $v"
      KSUD_VERBS_SRC+=("$v")
      KSUD_VERBS_FOUND=$((KSUD_VERBS_FOUND+1))
    else
      fail "verbe ABSENT du binaire : $v"
      KSUD_VERBS_MISSING=$((KSUD_VERBS_MISSING+1))
    fi
  done
fi

# Priorité 2 : source (si binaire absent)
if [[ -z "$KSUD_BIN" || ! -f "$KSUD_BIN" ]]; then
  if [[ $KSUD_OK -eq 1 ]]; then
    h2 "Inspection source (binaire non fourni)"
    for v in "${DRIVER_BOOT_VERBS[@]}"; do
      if grep -rqF "\"$v\"" "$KSUD_SRC_DIR/userspace/ksud/src" 2>/dev/null; then
        ok "verbe présent dans le source : $v"
        KSUD_VERBS_FOUND=$((KSUD_VERBS_FOUND+1))
      else
        fail "verbe ABSENT du source : $v"
        KSUD_VERBS_MISSING=$((KSUD_VERBS_MISSING+1))
      fi
    done
  fi
fi

if [[ $KSUD_VERBS_MISSING -gt 0 ]]; then
  fail "$KSUD_VERBS_MISSING verbe(s) de boot manquant(s) — ksud@dev n'est PAS aligné sur le driver"
  EXIT_CODE=2
fi

# =============================================================================
# SECTION 8 — Commandes supercall : driver vs ksud
# =============================================================================
h1 "8. COMMANDES SUPERCALL — DIFF DRIVER vs KSUD"

DRIVER_CMDS="$(mktemp)"
KSUD_CMDS="$(mktemp)"
trap 'rm -f "$DRIVER_CMDS" "$KSUD_CMDS"' EXIT

grep -rhoE 'KSU_IOCTL_[A-Z0-9_]+|KSU_CMD_[A-Z0-9_]+' \
  "$DRIVER_DIR/drivers/kernelsu/supercall" \
  "$DRIVER_DIR/drivers/kernelsu/include" 2>/dev/null \
  | sort -u > "$DRIVER_CMDS"

if [[ $KSUD_OK -eq 1 ]]; then
  grep -rhoE 'KSU_IOCTL_[A-Z0-9_]+|KSU_CMD_[A-Z0-9_]+' \
    "$KSUD_SRC_DIR/userspace/ksud/src" 2>/dev/null \
    | sort -u > "$KSUD_CMDS"
fi

DRIVER_CMD_COUNT=$(wc -l < "$DRIVER_CMDS")
KSUD_CMD_COUNT=$(wc -l < "$KSUD_CMDS")
info "Commandes côté driver : $DRIVER_CMD_COUNT"
info "Commandes côté ksud   : $KSUD_CMD_COUNT"

h2 "Commandes envoyées par ksud mais ABSENTES du driver"
ONLY_IN_KSUD="$(comm -13 "$DRIVER_CMDS" "$KSUD_CMDS" || true)"
if [[ -n "$ONLY_IN_KSUD" ]]; then
  fail "Ces commandes seront envoyées dans le vide (échec silencieux probable) :"
  while IFS= read -r c; do fail "  - $c"; done <<< "$ONLY_IN_KSUD"
  EXIT_CODE=2
else
  ok "Aucune commande ksud absente du driver (sur les constantes détectées)"
fi

h2 "Commandes du driver non utilisées par ksud (info)"
ONLY_IN_DRIVER="$(comm -23 "$DRIVER_CMDS" "$KSUD_CMDS" || true)"
if [[ -n "$ONLY_IN_DRIVER" ]]; then
  while IFS= read -r c; do info "  - $c"; done <<< "$ONLY_IN_DRIVER"
else
  info "  (aucune)"
fi

# =============================================================================
# SECTION 9 — Chemin d'installation ksud
# =============================================================================
h1 "9. CHEMIN D'INSTALLATION KSUD"

KSUD_PATH_EXPECTED=""
if [[ -f "$DRIVER_DIR/drivers/kernelsu/runtime/ksud.h" ]]; then
  KSUD_PATH_EXPECTED="$(grep -hoE 'KSUD_PATH "[^"]+"' "$DRIVER_DIR/drivers/kernelsu/runtime/ksud.h" | head -1 | grep -oE '/[^"]+')"
fi
[[ -z "$KSUD_PATH_EXPECTED" ]] && KSUD_PATH_EXPECTED="/data/adb/ksud"
info "Chemin attendu par le driver : $KSUD_PATH_EXPECTED"
info "Vérification runtime (à faire sur device) :"
info "  adb shell test -x $KSUD_PATH_EXPECTED && echo OK"

# =============================================================================
# SECTION 10 — Extraits utiles du binaire
# =============================================================================
h1 "10. EXTRAITS BINAIRE KSUD (si fourni)"

if [[ -n "$KSUD_BIN" && -f "$KSUD_BIN" ]]; then
  h2 "Taille et hash"
  info "size : $(stat -c%s "$KSUD_BIN") octets"
  info "sha256 : $(sha256sum "$KSUD_BIN" | awk '{print $1}')"

  h2 "Verbes de boot (strings)"
  for v in "${DRIVER_BOOT_VERBS[@]}"; do
    if strings "$KSUD_BIN" | grep -qxF "$v"; then
      ok "$v"
    else
      fail "$v"
    fi
  done

  h2 "Autres verbes potentiels (strings)"
  strings "$KSUD_BIN" | grep -E '^[a-z][a-z-]{3,30}$' | sort -u | head -40 | tee -a "$REPORT"
else
  warn "Binaire ksud non fourni — section sautée"
fi

# =============================================================================
# SECTION 11 — Verdict
# =============================================================================
h1 "11. VERDICT GLOBAL"

case "$EXIT_CODE" in
  0) log ""; log "  >>> COMPATIBLE <<<"; log "  UAPI match, verbes boot présents, pas de commande orpheline." ;;
  1) log ""; log "  >>> RISQUÉ <<<"; log "  Une ou plusieurs vérifications n'ont pas pu être faites." ;;
  2) log ""; log "  >>> INCOMPATIBLE <<<"; log "  Mismatch UAPI ou verbes/commandes manquants — ne pas flasher." ;;
  *) log ""; log "  >>> ERREUR <<<"; log "  Vérifs préalables échouées." ;;
esac

log ""
log "Rapport complet : $REPORT"
exit "$EXIT_CODE"
