# Projet : Application de paris sportifs
 
## Description. 
 
Application  de paris sportifs, construite comme un ensemble de services indépendants qui communiquent entre eux par des événements. Les utilisateurs peuvent consulter des matchs, parier avec un solde virtuel et recevoir leurs gains lorsque le match est terminé.

> Aucun argent réel n'est utilisé : les soldes et les mises sont purement fictifs.

## Services

| Service | Rôle | Commandes |
|---|---|---|
| **Matchs** | Gère les matchs, les cotes et les résultats. Émet un événement à chaque étape de la vie d'un match (créé, cotes modifiées, démarré, terminé, annulé). | `CréerMatch`, `ModifierCotes`, `DémarrerMatch`, `TerminerMatch`, `AnnulerMatch` |
| **Paris** | Permet de placer un pari (match, issue, mise) et suit son statut (en attente, accepté, refusé, gagné, perdu, remboursé). Conserve une copie locale des matchs et des portefeuilles pour valider un pari sans appeler les autres services. | `PlacerPari`, `ConfirmerPari`, `RefuserPari`, `RéglerPari`, `AnnulerPari` |
| **Portefeuille** | Gère les comptes et les soldes : débit de la mise lors d'un pari, crédit des gains lorsqu'il est gagné, remboursement si le match est annulé. | `CréerPortefeuille`, `DébiterPortefeuille`, `CréditerPortefeuille`, `RembourserPari`, `RechargerPortefeuille` |
| **Classement** | Projection : transforme les paris réglés en statistiques par parieur (nombre de paris, gagnés, perdus, mises, gains, bénéfice) pour classer les parieurs. Alimenté uniquement par les événements du service Paris. | Aucune |

## Interactions principales

- Le service **Matchs** informe le service **Paris** de chaque changement d'un match : création, modification des cotes, démarrage, fin ou annulation.
- Le service **Paris** demande au service **Portefeuille** de débiter la mise lors d'un pari (`PariPlacé`). Portefeuille confirme le débit (`SoldeModifié`) ou le refuse si le solde est insuffisant (`DébitRefusé`).
- À la fin d'un match, le service **Paris** règle les paris concernés et demande le crédit des gains (`PariGagné`).
- Si un match est annulé, le service **Paris** rembourse les paris concernés (`PariRemboursé`) et le service **Portefeuille** rend les mises.
- Le service **Portefeuille** informe le service **Paris** de la création des portefeuilles et de l'évolution des soldes (`PortefeuilleCréé`, `SoldeModifié`).
- Le service **Paris** informe le service **Classement** des paris gagnés et perdus (`PariGagné`, `PariPerdu`).

## Réplicas

| Réplica | Service | Source | Créé par | Mis à jour par |
|---|---|---|---|---|
| `MatchReplica` | Paris | Matchs | `MatchCréé` | `CotesModifiées`, `MatchDémarré`, `MatchTerminé`, `MatchAnnulé` |
| `PortefeuilleReplica` | Paris | Portefeuille | `PortefeuilleCréé` | `SoldeModifié` |

## Événements

| Événement | Émetteur | Récepteur |
|---|---|---|
| `MatchCréé`, `CotesModifiées`, `MatchDémarré`, `MatchTerminé`, `MatchAnnulé` | Matchs | Paris |
| `PariPlacé`, `PariRemboursé` | Paris | Portefeuille |
| `PariGagné` | Paris | Portefeuille, Classement |
| `PariPerdu` | Paris | Classement |
| `PortefeuilleCréé`, `SoldeModifié`, `DébitRefusé` | Portefeuille | Paris |

## Documentation JSON

- [`docs/services.json`](docs/services.json) : les services et leurs commandes.
- `services/{service}/commandes.json` : le détail des commandes de chaque service.
- `services/{service}/agregats.json` : les agrégats de chaque service, y compris les réplicas du service Paris.
- `events/*.json` : un fichier par événement échangé entre services.
- `projections/classement/` : l'agrégat et la requête du service Classement.

## Étape 5 : stockage dans Redis

Les agrégats de chaque service et les événements qu'ils échangent sont stockés dans Redis, uniquement avec des commandes `redis-cli`, sans code applicatif. Les agrégats sont des Hash. Les événements circulent dans des listes : chaque service publie les siens, un routeur les copie dans la file de chaque service récepteur, et chaque service les traite à son rythme, sans jamais appeler les autres.

Pour garder les données cohérentes, un agrégat et l'événement qu'il provoque sont écrits dans la même transaction. Et si un événement arrive deux fois, le service qui le reçoit l'ignore.

Pour le lancer (Docker Desktop requis), depuis la racine du dépôt :

```powershell
docker compose up -d redis
docker compose exec -T redis bash /scripts/run.sh routeur.lua
docker compose exec -T redis bash /scripts/run.sh 01-portefeuille-creer.redis
```

Les scripts suivants, de `02` à `12`, se lancent de la même façon, dans l'ordre. Le scénario complet, les étapes détaillées et les problèmes fréquents sont dans [`redis/README.md`](redis/README.md). Le choix de chaque clé et de chaque structure est expliqué dans [`redis/schema-cles.md`](redis/schema-cles.md).

## Étape 7 : amélioration avec des patterns

### Pattern outbox

Une commande modifie un agrégat et publie un événement. Si l'une des deux écritures réussit et pas l'autre, les services se désynchronisent : un solde débité sans que Paris le sache, ou un événement `SoldeModifié` publié pour un solde qui n'a pas changé.

Pour l'éviter, chaque service écrit l'agrégat et l'événement dans la **même transaction** `MULTI` / `EXEC` :

- l'agrégat est modifié dans les clés du service (`portefeuille:portefeuille:{id}`, `paris:pari:{id}`, `matchs:match:{id}`) ;
- l'événement est ajouté à la liste `events:published`, qui joue le rôle de **boîte d'envoi (outbox)**.

Les deux écritures sont donc appliquées ensemble ou pas du tout. Un **relais**, le routeur [`redis/routeur.lua`](redis/routeur.lua), lit ensuite l'outbox et copie chaque événement dans la file `events:{service}:ready` de chaque récepteur. Le routeur est une fonction Lua : la lecture de l'événement, sa copie et sa suppression de l'outbox sont elles aussi atomiques.

Exemple, commande `DébiterPortefeuille` ([`redis/05-portefeuille-debiter.redis`](redis/05-portefeuille-debiter.redis)) :

```text
MULTI
SADD portefeuille:evenements:traites PariPlacé:pari-042:1
SADD portefeuille:portefeuille:pf-001:paris-debites pari-042
HINCRBYFLOAT portefeuille:portefeuille:pf-001 solde -10
HINCRBY portefeuille:portefeuille:pf-001 version 1
RPUSH portefeuille:portefeuille:pf-001:mouvements '{"mouvementId":"mv-002","type":"DEBIT",...}'
RPUSH events:published '{"typeEvenement":"SoldeModifié",...}'
EXEC
```

Le pattern est appliqué à toutes les commandes qui émettent un événement : scripts `01`, `02`, `04`, `05`, `07`, `08` et `09`.

### Idempotence

Le routeur garantit qu'un événement est livré **au moins une fois**, pas exactement une fois. Si un service tombe en panne après avoir appliqué un événement mais avant de l'avoir acquitté, l'événement est remis dans sa file et livré une seconde fois. Appliquer deux fois `PariGagné` créditerait deux fois les gains.

L'idempotence est donc placée **chez le service récepteur**, au moment où il consomme un événement, car c'est lui seul qui sait si l'événement a déjà modifié son agrégat. Elle est appliquée à deux niveaux :

| Niveau | Clé | Rôle |
|---|---|---|
| Événement | `{service}:evenements:traites` (Set) | Contient l'identité `typeEvenement:agregatId:version` de chaque événement déjà appliqué. Avant de traiter un événement, le service vérifie avec `SISMEMBER` qu'il n'y est pas ; s'il y est, il l'acquitte sans rien modifier. |
| Métier | `portefeuille:portefeuille:{id}:paris-debites` et `paris-credites` (Sets) | Un même pari ne peut être débité, crédité ou remboursé qu'une seule fois, même si deux événements différents le demandent. |

L'ajout de l'identité dans `{service}:evenements:traites` fait partie de la transaction qui applique l'événement : l'agrégat ne peut pas être modifié sans que l'événement soit marqué comme traité, ni l'inverse.

Le script [`redis/12-doublon-et-panne.redis`](redis/12-doublon-et-panne.redis) le démontre : un `PariGagné` livré une seconde fois au service Classement est acquitté sans être recompté (`nombreParis` reste à 1), et un événement bloqué après une panne est remis dans la file pour être retraité.

## Équipe

- Christophe CUI
- Serenic MOHANRAJU
- Albin RIVIERE
- Nabil SAIED
- Arthus MEURET