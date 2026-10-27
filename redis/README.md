# Étape 7 : stockage dans Redis

Ce dossier contient les commandes Redis qui stockent les agrégats de chaque service (Matchs, Paris, Portefeuille, Classement) et les événements échangés entre eux. Les clés et les choix de structures sont expliqués dans [`schema-cles.md`](schema-cles.md).

Le scénario déroulé par les scripts : un utilisateur crée un portefeuille, un match est créé, l'utilisateur place un pari de 10 sur le match, le pari est confirmé, le match se joue et se termine, le pari est gagné, le portefeuille est crédité et le classement est mis à jour.

## Prérequis

- Docker Desktop installé et démarré.
- Un terminal ouvert **à la racine du dépôt** (là où se trouve `docker-compose.yml`). Les commandes ci-dessous sont en PowerShell.

## Lancer le projet

### 1. Démarrer Redis

```powershell
docker compose up -d redis
docker compose exec redis redis-cli PING
```

La réponse doit être `PONG`.

### 2. Charger le routeur d'événements (une seule fois)

```powershell
docker compose exec -T redis bash /scripts/run.sh routeur.lua
```

La réponse doit être `routeur`.

### 3. Exécuter les scripts dans l'ordre

Lancez-les **un par un**, dans l'ordre, et lisez le résultat avant de passer au suivant. Chaque script suppose que les précédents ont été exécutés.

```powershell
docker compose exec -T redis bash /scripts/run.sh 01-portefeuille-creer.redis
docker compose exec -T redis bash /scripts/run.sh 02-matchs-creer.redis
docker compose exec -T redis bash /scripts/run.sh 03-paris-recevoir-replicas.redis
docker compose exec -T redis bash /scripts/run.sh 04-paris-placer-pari.redis
docker compose exec -T redis bash /scripts/run.sh 05-portefeuille-debiter.redis
docker compose exec -T redis bash /scripts/run.sh 06-paris-confirmer-pari.redis
docker compose exec -T redis bash /scripts/run.sh 07-matchs-cycle-de-vie.redis
docker compose exec -T redis bash /scripts/run.sh 08-paris-regler-pari.redis
docker compose exec -T redis bash /scripts/run.sh 09-portefeuille-crediter.redis
docker compose exec -T redis bash /scripts/run.sh 10-classement-projection.redis
docker compose exec -T redis bash /scripts/run.sh 11-verifier.redis
docker compose exec -T redis bash /scripts/run.sh 12-doublon-et-panne.redis
```

| Script | Service | Ce qu'il fait |
|---|---|---|
| `01-portefeuille-creer` | Portefeuille | Commande `CréerPortefeuille` : agrégat, premier mouvement, événement `PortefeuilleCréé` |
| `02-matchs-creer` | Matchs | Commande `CréerMatch` : agrégat, index des matchs à venir, événement `MatchCréé` |
| `03-paris-recevoir-replicas` | Routeur, Paris | Le routeur distribue les 2 événements ; Paris crée les réplicas du match et du portefeuille |
| `04-paris-placer-pari` | Paris | Commande `PlacerPari` : pari en attente, cote figée, événement `PariPlacé` |
| `05-portefeuille-debiter` | Portefeuille | Commande `DébiterPortefeuille` : solde 100 → 90, événement `SoldeModifié` |
| `06-paris-confirmer-pari` | Paris | Réplica du solde mis à jour, commande `ConfirmerPari` : pari accepté |
| `07-matchs-cycle-de-vie` | Matchs | Commandes `ModifierCotes`, `DémarrerMatch`, `TerminerMatch` et leurs 3 événements |
| `08-paris-regler-pari` | Paris | Réplica du match mis à jour, commande `RéglerPari` : un pari gagné, un pari perdu |
| `09-portefeuille-crediter` | Portefeuille | Commande `CréditerPortefeuille` : solde 90 → 106,5 |
| `10-classement-projection` | Classement | Projection des paris en statistiques et classement par bénéfice |
| `11-verifier` | tous | Vérifications en lecture seule : files vides, états finaux, types des clés |
| `12-doublon-et-panne` | Classement | Événement reçu en double ignoré, événement bloqué après une panne récupéré |

### Comment lire ce qui s'affiche

- Les lignes qui commencent par `#` sont des commentaires du script.
- Les lignes qui commencent par `>` sont les commandes envoyées à Redis ; la ou les lignes suivantes sont leur résultat.
- Entre `MULTI` et `EXEC`, les commandes s'affichent `QUEUED` (mises en attente). Leurs résultats arrivent tous ensemble après `EXEC`, dans le même ordre que les commandes. Un `HSET` qui renvoie `0` n'a ajouté aucun champ nouveau, mais a bien mis à jour la valeur.
- Le résultat d'un `LMOVE` ou d'un `LPOP` est l'événement JSON concerné.

## Rejouer le scénario depuis le début

Les scripts ne sont pas faits pour être relancés sur des données existantes (ils ajouteraient des événements en double). Pour recommencer :

```powershell
docker compose down -v
docker compose up -d redis
docker compose exec -T redis bash /scripts/run.sh routeur.lua
```

Puis relancez les scripts 01 à 12.

> **Attention :** `down -v` supprime le conteneur **et le volume** `redis-data`, donc toutes les données Redis de ce projet. Sans l'option `-v`, les données sont conservées.

## Explorer Redis à la main

```powershell
docker compose exec redis redis-cli
```

Quelques commandes utiles une fois le scénario exécuté :

```text
HGETALL portefeuille:portefeuille:pf-001
LRANGE portefeuille:portefeuille:pf-001:mouvements 0 -1
ZRANGE classement:benefice 0 9 REV WITHSCORES
SCAN 0 COUNT 200
TYPE paris:pari:pari-042
```

Évitez `KEYS *` et `FLUSHALL`. Tapez `exit` pour quitter.

## Problèmes fréquents

| Message ou symptôme | Cause et solution |
|---|---|
| `Bind for 0.0.0.0:6379 failed: port is already allocated` | Un autre Redis utilise déjà le port 6379. Dans `docker-compose.yml`, remplacez `"6379:6379"` par `"6380:6379"`, puis `docker compose down` et `docker compose up -d redis`. |
| `service "redis" is not running` | Redis n'est pas démarré : `docker compose up -d redis`, puis `docker compose logs redis` en cas de doute. |
| `ERR Function not found` (ou similaire) à un `FCALL` | Le routeur n'est pas chargé, ou les données ont été effacées : relancez l'étape 2. |
| `bash: ... bad interpreter` ou `\r: command not found` | `run.sh` a des fins de ligne Windows (CRLF). Le fichier `.gitattributes` à la racine l'évite ; sinon, convertissez `run.sh` en LF dans votre éditeur. |
| Les résultats d'un script sont vides ou faux | Un script précédent a été sauté ou lancé deux fois. Rejouez le scénario depuis le début. |
| Les accents s'affichent mal dans la console | Problème d'affichage de PowerShell seulement : les données sont correctes dans Redis. |

## Limites de ces scripts

- Un seul client à la fois. Pour plusieurs clients simultanés, il faudrait `WATCH` ou un script Lua pour protéger les vérifications faites avant les écritures.
- Les vérifications (statut du match, solde suffisant, version du réplica) sont de simples lectures : la décision est prise à la main en lisant le résultat. Elle reviendrait au code d'un service dans une implémentation complète.
- Le scénario ne couvre pas le refus d'un débit (`DébitRefusé`) ni l'annulation d'un match (`MatchAnnulé`, `PariRemboursé`).
