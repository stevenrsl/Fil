# Plan des protocoles

| Priorité | Protocole | Stratégie retenue | État | Risque restant |
| --- | --- | --- | --- | --- |
| 1 | FTP/FTPS | libcurl système, `MLSD` puis `LIST` | en place, testé | reprise partielle, mode actif, certificats auto-signés |
| 2 | SFTP | `ssh -s sftp` + protocole v3 en Swift | en place, testé | confirmation d'empreinte, sandbox |
| 3 | WebDAV | URLSession + XML, HTTPS seulement | en place, testé | serveurs aux réponses atypiques |
| 4 | kDrive | WebDAV d'abord | en place, non éprouvé sur kDrive réel | limites et authentification propres à kDrive |
| 5 | Proton Drive | processus CLI officiel, téléchargé et vérifié par Fil | première intégration | évolution du CLI, sandbox, progrès CLI |
| — | MEGA | MEGAcmd officiel, installé et vérifié par Fil | en place, testé avec un faux MEGAcmd | format des sorties de MEGAcmd |
| — | Google Drive | API Drive v3 par URLSession, OAuth PKCE | en place, autorisation, liste et transfert vus sur un vrai compte | jetons de sept jours d'un projet « en test », audit de la portée `drive` |

Tous les fournisseurs respectent `RemoteFileProvider`. Ils n'exposent aucun type de bibliothèque au modèle ni aux vues, traduisent leurs erreurs en `ProviderError` lisibles et s'annulent par l'annulation de la tâche Swift.

## Détails par protocole

**FTP/FTPS** (`Transfer/FTP/`). Une connexion libcurl réutilisée pour la navigation ; une connexion par transfert. Chemins absolus (`%2F`) et un seul `CWD` (`SINGLECWD`). Mode passif en ignorant l'adresse annoncée par le serveur (NAT). FTPS : explicite sauf sur le port 990.

**SFTP** (`Transfer/SFTP/`). Les options en ligne de commande priment sur `~/.ssh/config` ; le port 22 et l'utilisateur vide ne sont pas imposés, pour qu'un alias garde les siens. 64 requêtes de 32 Kio en vol. Les liens sont résolus par `STAT` pour savoir s'ils mènent à un dossier.

**Google Drive** (`Transfer/GoogleDrive/`). À la racine, trois dossiers : Mon Drive (ouvert par défaut), Partagés avec moi, Drive partagés ; ces trois-là ne reçoivent rien directement. Chemins traduits en identifiants par un cache reconstructible ; noms en double affichés « nom (2) ». Envoi direct sous le nom final (le Drive ne publie qu'un envoi complet), remplacement par nouvelle version, suppression vers la corbeille, documents Google exportés en formats bureautiques.

**WebDAV** (`Transfer/WebDAV/`). `PROPFIND` profondeur 1, espaces de noms traités, seules les propriétés en 2xx retenues. La racine WebDAV de la connexion est la limite de navigation. `DELETE` récursif natif, `MKCOL` pour les dossiers.

**kDrive** (même fournisseur WebDAV, `https://<identifiant>.connect.kdrive.infomaniak.com`). Les dossiers de l'organisation sont dans « Common documents », à la racine. Les dossiers de base de kDrive (`Private`, `Common documents`, `Shared`) ne se renomment ni ne se suppriment depuis Fil ; un refus d'écrire à la racine ou dans l'un d'eux dit où déposer. « Partagés avec moi » n'est pas atteignable par WebDAV. Un kDrive par connexion.

## Envoi atomique et reprise, par protocole

| | Taille | Renommage (remplace) | Reprise de téléchargement | Reprise d'envoi |
| --- | --- | --- | --- | --- |
| FTP / FTPS | `SIZE`, repli sur le listing | `RNFR`/`RNTO`, repli par mise de côté | `REST` | `APPE`, lecture positionnée à la main |
| SFTP | `STAT` | `posix-rename@openssh.com`, repli `RENAME` puis mise de côté | lectures à décalage explicite | écritures à décalage explicite, sans troncature |
| WebDAV | `HEAD`, repli `PROPFIND` | `MOVE` + `Overwrite: T` | `Range`, repli à zéro si 200 ou 416 | non : un `PUT` repart du début |
| Google Drive | métadonnées relues chez Google | nom changé, l'ancien à la corbeille | `Range`, repli à zéro ; export entier | non ; envoi direct, publié seulement complet |

Dans tous les cas, l'envoi se fait vers `nom.filpart`, la taille est vérifiée avant le renommage au-delà de 4 Mio ou après une reprise, et un serveur qui refuse le renommage reçoit un envoi direct, signalé dans le plateau.

## Confiance par protocole

| | Première rencontre | Ce qui est retenu | Si ça change |
| --- | --- | --- | --- |
| SFTP | connexion d'essai sans authentification, empreinte montrée | la clé, dans le fichier de Fil | refus (« l'empreinte a changé ») |
| FTPS | certificat relevé par `AUTH TLS` puis TLS sur place, empreinte SHA-256 montrée | le certificat, épinglé pour la connexion | refus (« le certificat a changé ») |
| WebDAV (HTTPS) | certificat du défi de confiance d'`URLSession` | idem | idem |

Un certificat que macOS reconnaît n'est jamais épinglé : il passe comme avant.
