#!/usr/bin/env bash
# Spike S4 : prépare les images de test dans registry.s7.internal/s7/s4-test, depuis debian222.
#   :signe     = copie d'une image de la CI, signée avec la clé DE TEST (jamais la clé du projet)
#   :non-signe = copie d'une autre image de la CI (autre digest), jamais signée
# Le registre n'est résolu que depuis les VM : les commandes tournent sur s7-forge, dans /tmp/s4, supprimé à la fin.
# Usage : S4_KEY=/chemin/spike.key S4_PASSWORD_FILE=/chemin/spike.password bash security/kyverno/s4/images.sh SRC_SIGNE SRC_NON_SIGNE
#   (clé et mot de passe hors du dépôt ; SRC_* = tags de registry.s7.internal/s7/demo-app)
# shellcheck source=../../../infra/lib.sh
source "$(dirname "$0")/../../../infra/lib.sh"
: "${S4_KEY:?S4_KEY : chemin de la clé privée de test (hors du dépôt)}"
: "${S4_PASSWORD_FILE:?S4_PASSWORD_FILE : fichier du mot de passe de la clé de test}"
[[ $# -eq 2 ]] || die "usage : $0 TAG_DEMO_APP_A_SIGNER TAG_DEMO_APP_NON_SIGNE"
[[ -x "$S7_BIN/cosign" ]] || die "cosign absent de $S7_BIN (version et somme : versions.yaml)"

remote="$(mktemp)"
cat > "$remote" <<'EOF'
set -eu
cd /tmp/s4
export DOCKER_CONFIG=/tmp/s4/docker
mkdir -p -m 700 docker
read -r REGPW; read -r COSIGN_PASSWORD; export COSIGN_PASSWORD
printf %s "$REGPW" | crane auth login registry.s7.internal -u ci --password-stdin >/dev/null; unset REGPW
R=registry.s7.internal/s7
crane copy "$R/demo-app:$1" "$R/s4-test:signe"
crane copy "$R/demo-app:$2" "$R/s4-test:non-signe"
A=$(crane digest "$R/s4-test:signe"); B=$(crane digest "$R/s4-test:non-signe")
echo "signe = $A ; non-signe = $B"
[ "$A" != "$B" ] || { echo "les deux images ont le meme digest"; exit 1; }
./cosign sign --yes --key spike.key --signing-config signing-config.json "$R/s4-test@$A"
./cosign verify --key spike.pub --insecure-ignore-tlog=true "$R/s4-test@$A" >/dev/null
! ./cosign verify --key spike.pub --insecure-ignore-tlog=true "$R/s4-test@$B" >/dev/null 2>&1
EOF
vssh s7-forge "rm -rf /tmp/s4 && mkdir -m 700 /tmp/s4"
vscp s7-forge "$S7_BIN/cosign" /tmp/s4/cosign
vscp s7-forge "$S4_KEY" /tmp/s4/spike.key
vscp s7-forge "${S4_KEY%.key}.pub" /tmp/s4/spike.pub
vscp s7-forge "$S7_ROOT/security/cosign/signing-config.json" /tmp/s4/signing-config.json
vscp s7-forge "$remote" /tmp/s4/images.sh
rm -f "$remote"
rc=0
printf '%s\n%s\n' "$(cat "$S7_SECRETS/registry-ci.password")" "$(cat "$S4_PASSWORD_FILE")" \
  | vssh s7-forge "sh /tmp/s4/images.sh '$1' '$2'" || rc=$?
vssh s7-forge "rm -rf /tmp/s4"
[[ $rc -eq 0 ]] && ok "images de test prêtes (signe vérifiée, non-signe sans signature)" || die "préparation échouée"
