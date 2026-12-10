# Étape 5 : stockage dans Redis

Ce dossier contient les commandes Redis qui stockent les agrégats de chaque service et les événements qu'ils échangent. Aucun code applicatif : tout se fait avec `redis-cli`.

## Principe

- **Un seul Redis, une famille de clés par service.** Chaque clé commence par le nom du service qui en est propriétaire (`matchs:`, `paris:`, `portefeuille:`, `classement:`). Seul ce service écrit dans ses clés.
- **Les agrégats sont des Hash** (champs plats : `solde`, `statut`, `coteDomicile`…). Les parties imbriquées du JSON sont mises à plat, sauf l'historique des mouvements, qui est une List.
- **Les événements voyagent dans des Lists**, comme dans le cours : une liste de publication, un routeur, puis une file `ready` et une file `processing` par service récepteur.
- **Un agrégat et l'événement qu'il provoque sont écrits dans la même transaction** (`MULTI` / `EXEC`) : on ne peut pas avoir un solde modifié sans l'événement `SoldeModifié`, ni l'inverse.

## Les clés

### Service Matchs

| Clé | Type | Contenu |
|---|---|---|
| `matchs:match:{matchId}` | Hash | Agrégat `Match` : équipes, heure, statut, cotes, résultat (champs absents tant que le match n'est pas terminé), version |
| `matchs:index:programmes` | Sorted Set | Matchs à venir, score = heure de début (timestamp Unix). Sert à répondre à « matchs à venir » dans l'ordre |

### Service Paris

| Clé | Type | Contenu |
|---|---|---|
| `paris:pari:{pariId}` | Hash | Agrégat `Pari` : sélection, mise, **cote figée**, statut, version |
| `paris:utilisateur:{utilisateurId}:paris` | Set | Index : les paris d'un utilisateur |
| `paris:match:{matchId}:paris` | Set | Index : les paris d'un match (pour les régler à la fin du match) |
| `paris:replica:match:{matchId}` | Hash | Réplica du match, mis à jour uniquement par les événements de Matchs |
| `paris:replica:portefeuille:{portefeuilleId}` | Hash | Réplica du portefeuille (solde indicatif), mis à jour par les événements de Portefeuille |
| `paris:replica:portefeuille-de:{utilisateurId}` | String | Index : portefeuilleId d'un utilisateur |
| `paris:evenements:traites` | Set | Événements déjà appliqués (idempotence) |

### Service Portefeuille

| Clé | Type | Contenu |
|---|---|---|
| `portefeuille:portefeuille:{portefeuilleId}` | Hash | Agrégat `Portefeuille` : utilisateur, solde, devise, version |
| `portefeuille:portefeuille:{id}:mouvements` | List | Historique ordonné, un mouvement JSON par élément |
| `portefeuille:portefeuille:{id}:paris-debites` | Set | Paris déjà débités (invariant : jamais deux fois) |
| `portefeuille:portefeuille:{id}:paris-credites` | Set | Paris déjà crédités, gain ou remboursement (invariant : jamais deux fois) |
| `portefeuille:email:{email}` | String | Unicité de l'email, écrite avec `SET ... NX` |
| `portefeuille:evenements:traites` | Set | Événements déjà appliqués (idempotence) |

### Service Classement (projection)

| Clé | Type | Contenu |
|---|---|---|
| `classement:parieur:{utilisateurId}` | Hash | Agrégat `ClassementParieur` : nombre de paris, gagnés, perdus, mises, gains, bénéfice |
| `classement:parieur:{utilisateurId}:paris-traites` | Set | Paris déjà comptés (`parisTraites` de l'agrégat) |
| `classement:benefice` | Sorted Set | Index de classement : membre = utilisateurId, score = bénéfice. Le top 10 est `ZRANGE ... 0 9 REV` |
| `classement:evenements:traites` | Set | Événements déjà appliqués (idempotence) |

### Événements

| Clé | Type | Rôle |
|---|---|---|
| `events:published` | List | Tous les services y ajoutent leurs événements (`RPUSH`) |
| `events:routeur:processing` | List | Événement en cours de routage |
| `events:{service}:ready` | List | File d'entrée d'un service (`paris`, `portefeuille`, `classement`) |
| `events:{service}:processing` | List | Événement en cours de traitement par ce service |

Chaque événement est la ligne JSON du fichier `events/` correspondant, sans le champ `description` (qui documente le type d'événement, pas le message).

## Comment un événement est traité

1. Un service ajoute l'événement à `events:published` (`RPUSH`), dans la même transaction que la modification de son agrégat.
2. Le routeur (`routeur.lua`) lit le champ `recepteur` et copie l'événement dans `events:{récepteur}:ready` pour chaque récepteur. Un événement à plusieurs récepteurs, comme `PariGagné`, est copié dans chaque file : les services ne se partagent pas les événements.
3. Le service récepteur déplace l'événement vers sa liste `processing` (`LMOVE`), l'applique, puis l'acquitte (`LPOP`).
4. Avant d'appliquer, il vérifie avec `SISMEMBER` que l'identité `typeEvenement:agregatId:version` n'est pas déjà dans `{service}:evenements:traites`. L'ajout dans ce Set fait partie de la transaction qui applique l'événement. Un événement livré deux fois n'a donc aucun effet la seconde fois.

## Choix et limites

- **Aucune clé n'a de TTL.** Les agrégats, les files et les Sets d'idempotence ne doivent jamais expirer. Redis est lancé avec `noeviction` : si la mémoire est pleine, il refuse d'écrire au lieu d'effacer des clés.
- **Ce qui grandit sans limite** : les Sets `evenements:traites`, les `mouvements` et les `paris-traites`. Dans un vrai système, on les surveillerait et on archiverait les anciennes entrées.
- **Les vérifications sont de simples lectures** (statut du match, solde suffisant, version du réplica). Entre la lecture et l'écriture, un autre client pourrait modifier la donnée ; le code applicatif devrait alors utiliser `WATCH` ou un script Lua. Les scripts de ce dossier exécutent un seul client à la fois.
- **Ordre des événements** : le routage garde l'ordre de publication, mais la comparaison de `version` entre l'événement et le réplica (ignorer un événement plus ancien) n'est pas faite ici : elle demande de la logique et reviendra à l'implémentation.
- **L'acquittement par `LPOP`** retire le plus ancien élément de `processing`. C'est correct car les scripts traitent un événement à la fois ; un vrai consommateur utiliserait `LREM` avec la valeur exacte, comme dans le cours.
