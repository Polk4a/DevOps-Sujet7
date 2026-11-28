#!/usr/bin/env bash
# Spike S4 : protocole de docs/spikes/S4.md sur le namespace s4-test (jamais demo).
# Usage : S4_PUB=/chemin/spike.pub bash security/kyverno/s4/protocole.sh audit|deny|cpol|urgence|secours|fin
#   audit   : ImageValidatingPolicy en Audit, 4 pods, rapports
#   deny    : même politique en Deny, messages de refus et durée de chaque kubectl apply
#   cpol    : ClusterPolicy (API dépréciée) en Enforce, puis avec cosignOCI11
#   urgence : suppression des webhooks kyverno-* et délai de recréation
#   secours : politique repassée en Audit (vraie procédure de secours)
#   fin     : nettoyage (politiques, namespace s4-test) et RAM de Kyverno
# shellcheck source=../../../infra/lib.sh
source "$(dirname "$0")/../../../infra/lib.sh"
: "${S4_PUB:?S4_PUB : chemin de la clé publique de test (spike.pub)}"
set +e
S4="$S7_ROOT/security/kyverno/s4"
ms() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }
ivpol() { bash "$S4/render.sh" "$S4/ivpol-signature.yaml" "$S4_PUB" | sed "s/validationActions: \[Audit\]/validationActions: [$1]/"; }
cpol() { bash "$S4/render.sh" "$S4/cpol-signature.yaml" "$S4_PUB" | sed 's/failureAction: Audit/failureAction: Enforce/'; }
pod() { python3 -I -c 'import sys; print([d for d in open(sys.argv[1]).read().split("\n---\n") if "name: "+sys.argv[2]+"," in d][0])' "$S4/pods-test.yaml" "$1"; }
pods_off() { kctl delete -f "$S4/pods-test.yaml" --ignore-not-found --wait=true >/dev/null 2>&1; }
apply_each() {
  local p t0
  for p in pod-signe pod-non-signe pod-autre-registre pod-init-non-signe; do
    t0=$(date +%s%N); out=$(pod "$p" | kctl apply -f - 2>&1); echo "[$p] ($(ms "$t0") ms) $(tr -s '\n' ' ' <<<"$out")"
  done
}
admitted_image() { kctl -n s4-test get pod pod-signe -o jsonpath='{.spec.containers[*].image}{"\n"}' 2>&1; }

case "${1:-}" in
audit)
  kctl apply -f "$S4/namespace.yaml"
  ivpol Audit | kctl apply -f -
  sleep 5; kctl get imagevalidatingpolicies
  pods_off; apply_each
  kctl -n s4-test get pods -o custom-columns='POD:.metadata.name,IMAGES:.spec.containers[*].image,INIT:.spec.initContainers[*].image'
  sleep 30; kctl -n s4-test get policyreports -o wide
  kctl -n s4-test get policyreports -o json | python3 -I -c '
import json, sys
for r in json.load(sys.stdin)["items"]:
    for x in r.get("results", []): print(r["scope"]["name"], "|", x.get("result"), "|", x.get("message", "")[:200])'
  pods_off ;;
deny)
  ivpol Deny | kctl apply -f -; sleep 5
  pods_off; apply_each
  echo "image du pod admis : $(admitted_image)" ;;
cpol)
  kctl delete imagevalidatingpolicy s4-verify-signature --ignore-not-found; pods_off
  echo "--- Audit avec mutateDigest (refusé par Kyverno)"
  bash "$S4/render.sh" "$S4/cpol-signature.yaml" "$S4_PUB" | kctl apply -f - 2>&1
  echo "--- Enforce"; cpol | kctl apply -f - 2>&1; sleep 10
  apply_each; echo "image du pod admis : $(admitted_image)"; pods_off
  echo "--- Enforce + cosignOCI11"
  cpol | sed 's/^\(          \)required: true/\1required: true\n\1cosignOCI11: true/' | kctl apply -f - 2>&1; sleep 10
  apply_each; pods_off
  kctl delete clusterpolicy s4-legacy-verify-signature 2>&1 ;;
urgence)
  ivpol Deny | kctl apply -f -; sleep 5; pods_off
  t0=$(date +%s%N)
  kctl get validatingwebhookconfigurations,mutatingwebhookconfigurations -o name | grep '/kyverno-' \
    | xargs "$S7_BIN/k3s" kubectl --kubeconfig "$S7_KUBECONFIG" delete
  echo "--- juste après suppression ($(ms "$t0") ms)"; pod pod-non-signe | kctl apply -f - 2>&1
  for _ in $(seq 1 90); do
    kctl get validatingwebhookconfiguration kyverno-resource-validating-webhook-cfg >/dev/null 2>&1 && break; sleep 1
  done
  echo "--- webhooks recréés après $(ms "$t0") ms"
  kctl get validatingwebhookconfigurations,mutatingwebhookconfigurations -o name | grep -c kyverno
  pods_off ;;
secours)
  t0=$(date +%s%N)
  kctl patch imagevalidatingpolicy s4-verify-signature --type merge -p '{"spec":{"validationActions":["Audit"]}}'
  for _ in $(seq 1 30); do out=$(pod pod-non-signe | kctl apply -f - 2>&1); grep -q created <<<"$out" && break; sleep 1; done
  echo "$out (admis après $(ms "$t0") ms)"; pods_off ;;
fin)
  pods_off
  kctl delete imagevalidatingpolicy s4-verify-signature --ignore-not-found
  kctl delete clusterpolicy s4-legacy-verify-signature --ignore-not-found 2>&1 | grep -v '^Warning'
  kctl top pods -n kyverno
  kctl delete namespace s4-test --ignore-not-found ;;
*) die "usage : S4_PUB=... $0 audit|deny|cpol|urgence|secours|fin" ;;
esac
