#!/usr/bin/env bash
# Usage: load-ssm-config.sh <VAR>...
# Para cada <VAR> que el job todavía no tenga (una variable de GitHub gana),
# lee el parámetro /mincome/production/<VAR> de SSM Parameter Store y lo deja
# en $GITHUB_ENV. Terraform publica ahí lo que crea (terraform/ssm.tf) y los
# despliegues, la URL del API y el trigger de Cognito: así nadie copia salidas
# a mano. Requiere credenciales de AWS ya configuradas.
set -euo pipefail
prefix=${SSM_PREFIX:-/mincome/production}

missing=()
for name in "$@"; do
  value=${!name:-}
  if [ -z "$value" ]; then
    value=$(aws ssm get-parameter --name "$prefix/$name" --query Parameter.Value --output text 2>/dev/null || true)
    # El CLI imprime "None" cuando no hay valor.
    if [ "$value" = None ]; then value=; fi
    # Un valor con saltos de línea podría inyectar otras variables en GITHUB_ENV.
    if [[ "$value" == *$'\n'* ]]; then
      echo "::error::$prefix/$name tiene saltos de línea"
      exit 1
    fi
    if [ -n "$value" ]; then echo "${name}=${value}" >>"$GITHUB_ENV"; fi
  fi
  if [ -z "$value" ]; then missing+=("$name"); fi
done

if [ ${#missing[@]} -gt 0 ]; then
  echo "::error::Falta en SSM ($prefix) o como variable de GitHub: ${missing[*]}. Corre antes el workflow que lo publica (Infra, y Deploy del backend)."
  exit 1
fi
