

REDIS_CLI="${REDIS_CLI:-redis-cli}"
fichier="$(dirname "$0")/$1"

if [ ! -f "$fichier" ]; then
  echo "Fichier introuvable : $1"
  exit 1
fi

case "$1" in
  *.lua)
    $REDIS_CLI -x FUNCTION LOAD REPLACE < "$fichier"
    exit $?
    ;;
esac

bloc=""
en_transaction=0

while IFS= read -r ligne || [ -n "$ligne" ]; do
  ligne="${ligne%$'\r'}"                      

  if [ -z "${ligne// }" ]; then
    continue
  fi

  case "$ligne" in
    "#"*)
      echo "$ligne"
      continue
      ;;
  esac

  echo "> $ligne"

  if [ "$ligne" = "MULTI" ]; then
    en_transaction=1
    bloc="MULTI"$'\n'
    continue
  fi

  if [ "$en_transaction" = 1 ]; then
    bloc+="$ligne"$'\n'
    if [ "$ligne" = "EXEC" ]; then
      printf '%s' "$bloc" | $REDIS_CLI
      en_transaction=0
      bloc=""
    fi
    continue
  fi

  printf '%s\n' "$ligne" | $REDIS_CLI
done < "$fichier"
