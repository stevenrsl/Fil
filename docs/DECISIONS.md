# Décisions

## 2026-12-02 · FTPS : le certificat approuvé est épinglé par sa clé publique

**Décision.** En plus de donner le certificat approuvé à libcurl comme unique autorité (`CURLOPT_CAINFO`, nom non vérifié), [`FTPProvider`](../Sources/Fil/Transfer/FTP/FTPProvider.swift) exige que le serveur présente cette clé-là : `CURLOPT_PINNEDPUBLICKEY` reçoit l'empreinte SHA-256 de son `SubjectPublicKeyInfo` ([`PinnedCertificates.publicKeyPin`](../Sources/Fil/Transfer/Trust/TrustStores.swift), lue dans le PEM par [`SubjectPublicKeyInfo`](../Sources/Fil/Transfer/Trust/TrustStores.swift)). Une clé différente répond `CURLE_SSL_PINNEDPUBKEYNOTMATCH`, traduit en « le certificat a changé », comme avant. Les réglages de sécurité de libcurl (`USE_SSL`, `CAINFO`, `PINNEDPUBLICKEY`, `SSL_VERIFYHOST`) passent par [`CurlHandle.require`](../Sources/Fil/Transfer/FTP/Curl.swift) : un refus arrête la connexion au lieu de l'affaiblir en silence. Un certificat approuvé dont le fichier ne se relit plus empêche la connexion, avec une phrase.

**Pourquoi.** Audit de sécurité du 2026-12-01, constat E1. `CAINFO` seul accepte tout certificat qui *remonte* au certificat approuvé, et le nom n'est pas vérifié : un certificat signé par lui passait (prouvé par `testFTPSPinIsTheApprovedKeyNotAChainOfTrust`, serveur de test signé par une autorité locale). La libcurl de macOS peut aussi se rabattre sur le trousseau du système selon son moteur TLS : un certificat public pour un tout autre domaine aurait pu suffire. L'empreinte de la clé ne dépend d'aucune chaîne.

**Limites connues.** Le serveur qui renouvelle son certificat en gardant sa clé reste accepté, ce qui est souhaitable ; un renouvellement avec une nouvelle clé redemande l'approbation (« Avant / Maintenant »). WebDAV comparait déjà l'empreinte du certificat lui-même dans le défi d'`URLSession`.

## 2026-12-02 · Un nom venu d'un serveur ne sort jamais du dossier local choisi

**Décision.** Deux barrières, d'après l'audit de sécurité du 2026-12-01 (constat C1, critique).
- **Listings.** SFTP, MEGA et Proton écartent toute entrée dont le nom n'est pas une seule entrée de dossier : vide, `.`, `..`, `/` ou NUL ([`RemotePath.isEntryName`](../Sources/Fil/Model/Remote.swift)). FTP, WebDAV et Google Drive les écartaient ou les réécrivaient déjà.
- **Côté Mac et iPhone.** Tout nom distant qui devient un chemin local passe par [`LocalNaming.safeComponent`](../Sources/Fil/Transfer/LocalNaming.swift) : `/` devient `∕`, les caractères de contrôle et les marques de sens d'écriture disparaissent, `.` et `..` deviennent « Sans nom ». Puis [`LocalNaming.confined`](../Sources/Fil/Transfer/LocalNaming.swift) vérifie que le chemin reste dans le dossier visé, sinon le transfert échoue avec une phrase. C'est le cas des téléchargements de fichiers et de dossiers ([`TransferRunner`](../Sources/Fil/Transfer/TransferRunner.swift)), de « Modifier » ([`EditCoordinator`](../Sources/Fil/App/EditCoordinator.swift)), des dossiers d'arrivée de MEGA et Proton, et de l'aperçu photo iOS. Le nom distant, lui, ne change pas : renommer ou supprimer vise toujours le vrai fichier.
- **« Modifier ».** Une session n'efface plus que son propre dossier, reconstruit depuis son identifiant, jamais le dossier parent de la copie.

**Pourquoi.** Un serveur compromis, ou quelqu'un qui écrit dans un dossier MEGA ou Proton partagé (les noms y sont chiffrés, le serveur ne peut pas les valider), pouvait nommer un fichier `../../.zshrc`. Un téléchargement l'écrivait hors du dossier choisi. « Modifier » écrasait `~/.zshrc`, puis « Abandonner » ou la fermeture de Fil effaçait récursivement le dossier parent du chemin traversé.

**Limites connues.** Une entrée écartée n'apparaît pas, sans phrase : seul un serveur hostile ou cassé en produit. Les autres constats de l'audit sont dans `NEXT.md`.

## 2026-12-01 · L'app iPhone et iPad prend l'identifiant `eu.stevenrsl.fil`

**Décision.** [`iOS/Fil.xcodeproj`](../iOS/Fil.xcodeproj/project.pbxproj) passe de `com.fil.app` à `eu.stevenrsl.fil`. Le Mac garde `com.fil.app` ([`Support/Info.plist`](../Support/Info.plist)) : ses préférences et ses accès au trousseau restent en place. Le service Keychain `com.fil.connections` ne change pas.

**Pourquoi.** Apple refuse d'enregistrer `com.fil.app` pour l'équipe de développement : l'identifiant appartient déjà à un autre développeur. `eu.stevenrsl.fil` suit le préfixe des autres apps de l'équipe (Cairn, Journal) et y était déjà enregistré par une ancienne copie de Fil sur l'iPhone ; un profil gratuit n'accepte que trois apps à la fois sur un appareil. Sans identifiant enregistré, pas de profil, donc pas d'installation sur un iPhone. Le Mac signé « Apple Development » sans profil n'en a pas besoin.

**Limites connues.** Les deux apps n'ont plus le même identifiant : une future distribution du Mac (Developer ID, notarisation) devra aussi quitter `com.fil.app`, et le client OAuth Google de type iOS, créé pour `com.fil.app`, devra être refait pour `eu.stevenrsl.fil` quand Google Drive arrivera sur iPhone.

## 2026-12-01 · Deux modes sur les couleurs de l'année Pantone : Nuage (2026) et Embruns (2027)

**Décision.** [`ThemeID`](../Sources/Fil/Model/ThemeID.swift) gagne `nuage` et `embruns`, rangés avant Net ; leurs couleurs vivent dans [`PaletteSet`](../Sources/Fil/Design/Theme.swift), avec les mêmes dix-sept jetons que les autres modes, en clair et en sombre.
- **Nuage** part de PANTONE 11-4201 Cloud Dancer (#F0EEE9), couleur de l'année 2026. Un blanc ne fait pas un accent : il devient le fond en clair et le texte du bouton principal, puis l'encre et le bouton principal en sombre. En clair, le bouton prend un gris d'orage bleuté (#46525F, 6,9:1 avec son texte), assez différent du graphite d'Ardoise.
- **Embruns** part de PANTONE 14-4812 Aqua Splash (#85CED1), couleur de l'année 2027, annoncée par Pantone le 2026-12-01. Tel quel, c'est le bouton principal et la barre de progression en sombre (8,4:1 avec son texte sombre). En clair, il tomberait à 1,7:1 contre le fond : le bouton prend la même teinte assombrie (#1D7175, 5,5:1 avec son texte blanc), l'aqua reste dans les fonds et les lavis.

Les noms affichés sont des mots français ordinaires, pas les noms déposés de Pantone, pour ne pas ressembler à une marque ; la référence Pantone est dans les commentaires du code et ici. [`ThemeContrastTests`](../Tests/FilTests/ThemeTests.swift) vérifie les deux modes comme les autres (toutes les paires, aucune exception) et fige les valeurs Pantone là où elles servent telles quelles.

**Pourquoi.** Demandé : des modes graphiques sur les couleurs de l'année 2026 et 2027. Sources : pantone.com, page [Color of the Year 2026](https://www.pantone.com/na/en-us/color-of-the-year/2026) (qui se dessine elle-même avec `--cloud-dancer: #F0EEE9`), [communiqué 2027](https://www.pantone.com/na/en-us/articles/press-releases/pantone-announces-color-of-the-year-2027-aqua-splash) et page [Color of the Year 2027](https://www.pantone.com/na/en-us/color-of-the-year/2027) (dégradé qui finit sur `#85ced1`). Les fiches Pantone Connect (`/connect/11-4201-TCX`, `/connect/14-4812-TCX`) cachent l'hexadécimal derrière un abonnement ; les sites de conversion donnent les mêmes valeurs (le guide papier TPG d'Aqua Splash dit #85D0D1, Fil garde la valeur TCX du site de Pantone).

**Limites connues.** Les valeurs sRGB de Pantone sont des approximations écran. Pas encore regardés à l'écran (voir `docs/NEXT.md`).

## 2026-12-01 · kDrive : dossiers de base gardés, espaces partagés par WebDAV tels quels

**Décision.** Pas d'espaces inventés pour kDrive, contrairement à Google Drive : par WebDAV, kDrive montre déjà les dossiers de l'organisation comme un dossier ordinaire, « Common documents » (« Dossiers de l'organisation » sur le site), à sa racine. [`KDriveLayout`](../Sources/Fil/Transfer/WebDAV/KDriveLayout.swift) connaît ses dossiers de base (`Private`, `Common documents`, `Shared`, toujours en anglais) : [`WebDAVProvider`](../Sources/Fil/Transfer/WebDAV/WebDAVProvider.swift) refuse de les renommer ou de les supprimer, avant toute requête, et un 403 de kDrive à sa racine ou dans l'un d'eux devient une phrase qui dit où déposer. Le chemin compté est celui du serveur, racine WebDAV de la connexion comprise. Un compte avec plusieurs kDrive : une connexion par kDrive, comme aujourd'hui (l'identifiant fait partie de l'adresse). La note de la page de connexion le dit, Mac et iOS.

**Pourquoi.** Demandé : faire pour kDrive ce qui a été fait pour Google Drive. Mais ce qui manquait à Google Drive (des espaces hors de l'arborescence) n'existe pas ici pour les dossiers communs : ils sont déjà dans l'arborescence WebDAV (exemple d'adresse d'Infomaniak : `https://123456.connect.kdrive.infomaniak.com/Common documents/nom-du-dossier`, FAQ 2409). Infomaniak demande de ne pas renommer ni déplacer les dossiers par défaut, et recrée un dossier d'organisation supprimé (FAQ 2410) : Fil l'empêche avec une phrase plutôt que de laisser un renommage casser la synchronisation des autres appareils. Par l'API, la racine n'accepte pas de fichier et les dossiers de base n'acceptent que des dossiers (constaté par AeroFTP, documenté par rclone) ; WebDAV n'est pas documenté sur ce point, d'où une phrase seulement après un refus du serveur, jamais un refus deviné.

**Limites connues.** « Partagés avec moi » (ce que d'autres utilisateurs te partagent) n'est documenté nulle part comme accessible par WebDAV : l'atteindre demanderait l'API de kDrive (jeton d'API personnel, portée `drive`), donc une décision à part, après avoir vu la racine WebDAV d'un vrai kDrive. Ce que la racine WebDAV montre exactement (fichiers personnels à la racine, ou un dossier `Private` ; `Shared` présent ou non) n'est pas vérifié : sources en désaccord (rclone et AeroFTP : `Private` et `Common documents` par l'API ; client kDrive : `Common documents` et `Shared`).

## 2026-12-01 · Google Drive : trois espaces à la racine, Fil s'ouvre dans Mon Drive

**Décision.** La racine d'une connexion Google Drive montre trois dossiers ([`GoogleDriveSpace`](../Sources/Fil/Transfer/GoogleDrive/GoogleDriveAPI.swift)) : « Mon Drive », « Partagés avec moi » (`sharedWithMe = true`) et « Drive partagés » (`drives.list`, un dossier par Drive dont on est membre). Sans dossier choisi, la connexion s'ouvre dans Mon Drive ; un dossier choisi avant ce changement (`/Documents`) est lu comme `/Mon Drive/Documents` ([`GoogleDriveProvider.startingFolder`](../Sources/Fil/Transfer/GoogleDrive/GoogleDriveProvider.swift)). Dans un Drive partagé, les requêtes passent `corpora=drive&driveId=…` ; un dossier d'un Drive partagé atteint par un partage ou un raccourci se cherche avec `corpora=allDrives`, le reste dans le corpus par défaut. La racine, « Partagés avec moi » et « Drive partagés » n'existent pas dans le Drive : rien ne s'y dépose, avec une phrase qui dit où déposer. Les trois espaces et les Drive partagés eux-mêmes ne se renomment ni ne se suppriment depuis Fil. Un élément de « Partagés avec moi » se renomme, mais ne se supprime pas (il appartient à quelqu'un d'autre) et n'en sort pas (Google ne dit pas où il est rangé chez son propriétaire).

**Pourquoi.** Demandé. Même découpage que le site de Google Drive : chacun reconnaît où il est. Ouvrir dans Mon Drive garde le parcours de 3 h du matin tel qu'il était ; les deux autres espaces sont à un dossier au-dessus.

**Limites connues.** Les chemins enregistrés avant ce changement dans l'historique des transferts ou les éditions en cours pointent vers l'ancienne racine. « Drive partagés » apparaît même vide (un compte Gmail personnel n'en a souvent aucun). Les `corpora` des Drive partagés suivent la documentation de Google : pas encore vérifiés sur un vrai Drive partagé.

## 2026-12-01 · Google Drive par son API, autorisé par la page de Google

**Décision.** Nouveau protocole [`RemoteProtocol.googleDrive`](../Sources/Fil/Model/Remote.swift), sans adresse ni mot de passe ([`asksPassword`](../Sources/Fil/Model/Remote.swift), partagé avec Proton Drive), avec l'e-mail du compte. [`GoogleDriveProvider`](../Sources/Fil/Transfer/GoogleDrive/GoogleDriveProvider.swift) parle directement à l'API Drive v3 par URLSession, sans binaire ni SDK. L'accès s'obtient par OAuth 2.0 avec PKCE ([`GoogleOAuth`](../Sources/Fil/Transfer/GoogleDrive/GoogleOAuth.swift)) : à la première connexion, la page de Google s'ouvre dans la feuille d'authentification du système ([`WebAuthenticationSignIn`](../Sources/Fil/Transfer/GoogleDrive/WebAuthenticationSignIn.swift), `ASWebAuthenticationSession`), l'e-mail sert d'indice de compte, puis Fil vérifie que le compte autorisé est bien celui de la connexion avant de garder le jeton de renouvellement dans le trousseau, à la place du mot de passe (même entrée, même « Oublier »). Pendant un transfert, un accès retiré échoue en « identifiant refusé », jamais par une page qui s'ouvre. La portée est `drive` (tout le Drive : un client de transferts doit voir tous les fichiers). L'identifiant client est celui de Fil, de type « iOS » (pas de secret) : il vient de l'Info.plist (`FilGoogleClientID`, écrit par `Tools/bundle.sh` depuis `FIL_GOOGLE_CLIENT_ID` ou `Support/GoogleClientID.txt`) ou de la variable `FIL_GOOGLE_CLIENT_ID` pour `swift run` ([`GoogleOAuthClient`](../Sources/Fil/Model/GoogleOAuthClient.swift)). Sans lui, Google Drive est indisponible avec une phrase.

Le Drive range ses fichiers par identifiant et accepte deux noms identiques dans un dossier. [`GoogleDriveIndex`](../Sources/Fil/Transfer/GoogleDrive/GoogleDriveAPI.swift) garde le lien chemin → identifiant, reconstructible : un raté relit le Drive (une question par nom plutôt que tout le dossier), un « introuvable » sur un identifiant gardé fait oublier et relire, et le fichier visé par un transfert, un renommage ou une suppression est recherché à nouveau au-delà de 30 s (le Drive sert encore un fichier mis à la corbeille). Les doublons s'affichent « nom (2).ext », le plus récent gardant le nom ; un `/` dans un nom s'affiche `∕`. Les documents Google se téléchargent par export (Word, Excel, PowerPoint, PDF pour les dessins), avec l'extension ajoutée au nom ; formulaires, sites et cartes ne sont pas montrés. Les raccourcis mènent à leur cible et se suppriment eux-mêmes.

Un envoi au Drive n'apparaît qu'une fois complet : le nouveau [`RemoteFileProvider.uploadsAtomically`](../Sources/Fil/Transfer/RemoteFileProvider.swift) dit à [`TransferRunner`](../Sources/Fil/Transfer/TransferRunner.swift) d'envoyer sous le nom final, sans `.filpart`. Remplacer un fichier en fait une nouvelle version (même identifiant, même lien de partage, historique gardé) ; la taille reçue est contrôlée. Un renommage vers un nom pris met l'ancien à la corbeille une fois le nouveau en place ; un dossier n'est jamais créé en double ; une suppression va dans la corbeille de Google Drive. Téléchargement repris par `Range`, quatre fichiers à la fois ; une limite de débit (403 `userRateLimitExceeded`, 429) devient `connectionLimit`, que la file sait ralentir.

**Pourquoi.** Choisi en 2026-11 parmi les pistes natives (voir `NEXT.md`) : rclone reste écarté (binaire lourd, copies de transit), et Google n'a pas d'outil officiel en ligne de commande. L'API se suffit d'URLSession, va directement à la bonne place et prépare iOS. PKCE avec un client « iOS » évite tout secret embarqué ; la feuille du système partage les cookies du navigateur, et Fil ne voit jamais le mot de passe Google.

**Limites connues.** Un projet Google Cloud resté « en test » donne des jetons de renouvellement valables sept jours : il faut le publier (écran « application non vérifiée », 100 utilisateurs au plus) pour un accès durable, et la portée `drive` demande un audit de Google avant une vraie distribution. « Partagés avec moi » et les Drive partagés ne sont pas encore parcourables. Pas de reprise d'envoi. L'export d'un document Google est limité par Google à 10 Mo. Indisponible sur iPhone et iPad avec une phrase : la feuille d'autorisation n'y est pas branchée. Les tests passent par un faux Google ([`GoogleDriveTests`](../Tests/FilTests/GoogleDriveTests.swift)) ; le parcours réel (autorisation, liste, un transfert) a été vu le jour même sur un vrai compte, le reste est dans `NEXT.md`.

## 2026-11-27 · MEGA sans sortir de Fil : MEGAcmd installé par Fil, code de double authentification dans Fil

**Décision.** Si aucun MEGAcmd n'est installé (`/Applications`, `~/Applications`), [`MegaCMDInstaller`](../Sources/Fil/Transfer/MEGA/MegaCMD.swift) télécharge l'image officielle (`https://mega.nz/MEGAcmdSetup.dmg`, 57 Mo, universelle), la monte sans l'afficher (`hdiutil -nobrowse -readonly`), vérifie la signature de `MEGAcmd.app` (`SecStaticCodeCheckValidity`, toutes architectures et code imbriqué, exigence : identifiant `megacmd.mac`, Developer ID, équipe Mega Limited `T9RH74Y7L9`), la copie par `ditto` dans `~/Library/Application Support/Fil/MEGAcmd.app` (environ 110 Mo), revérifie la copie, puis démonte. Les commandes tournent depuis le dossier de MEGAcmd, parce que `mega-exec` démarre son serveur par `./mega-cmd` quand il n'est pas dans `/Applications`. Le serveur MEGAcmd reste lancé quand Fil se ferme : `mega-quit` laissait sous MEGAcmd 2.8.0 un processus qui écrit « program end » mais ne sort pas, garde la prise ouverte et ne répond plus (vu en usage réel : la connexion suivante attendait sans fin). Si `mega-whoami` ne répond pas en 20 s, [`MegaCMD.restartServer`](../Sources/Fil/Transfer/MEGA/MegaCMD.swift) arrête les `mega-cmd` de l'utilisateur (`pkill -x`, puis `-9`) et Fil redemande une fois ; la session est sur le disque et reprend. Quand le compte a la double authentification, l'échec devient [`ProviderError.oneTimeCodeRequired`](../Sources/Fil/Transfer/RemoteFileProvider.swift) : la page de connexion affiche un champ « Code » pour cette connexion seulement ([`AppModel.oneTimeCodeRequestedFor`](../Sources/Fil/App/AppModel.swift)), et le code part une seule fois par `mega-login --auth-code=…` ([`OneTimeCodeAccepting`](../Sources/Fil/Transfer/RemoteFileProvider.swift)), sans jamais être enregistré.

**Pourquoi.** Demandé : tout doit se faire dans Fil, sans installer d'outil à la main ni passer par le Terminal. L'adresse de l'image ne porte pas de version, donc on ne peut pas épingler une empreinte comme pour Proton Drive : la signature notariée de Mega Limited est la garantie, et elle survit aux mises à jour de MEGAcmd. Une demande de code restée sans réponse peut finir avec le statut 0 : la sortie est lue avant le statut.

## 2026-11-27 · MEGA par MEGAcmd, sans rclone

**Décision.** Nouveau protocole [`RemoteProtocol.mega`](../Sources/Fil/Model/Remote.swift), sans adresse ni port ([`hasServerAddress`](../Sources/Fil/Model/Remote.swift), partagé avec Proton Drive), avec un e-mail et un mot de passe gardé dans le trousseau. [`MegaProvider`](../Sources/Fil/Transfer/MEGA/MegaProvider.swift) pilote MEGAcmd, l'outil officiel de MEGA, que l'utilisateur installe lui-même (`/Applications/MEGAcmd.app` ou le `PATH`). À la connexion, `mega-whoami` reprend la session du serveur MEGAcmd si c'est le même compte, sinon `mega-login` part avec le mot de passe du trousseau ; un autre compte déjà connecté est refusé avec une phrase, jamais déconnecté. Un téléchargement arrive dans un dossier caché à côté de sa destination, puis il est renommé : pas de copie, rien hors du volume d'arrivée. Une suppression va dans la corbeille de MEGA (`//bin`). MEGA accepte deux fichiers du même nom dans un dossier : `move` met donc l'ancien de côté avant de renommer, au lieu de laisser `mv` créer un doublon. MEGAcmd est derrière [`MegaCommandRunning`](../Sources/Fil/Transfer/MEGA/MegaProvider.swift), simulé dans [`MegaTests`](../Tests/FilTests/MegaTests.swift). Indisponible sur iOS, avec une phrase.

**Pourquoi.** rclone est écarté (binaire lourd, copies de transit). MEGA chiffre côté client et n'a pas d'API REST simple ; le SDK C++ officiel serait une dépendance lourde. MEGAcmd garde la session dans son serveur : Fil ne se reconnecte pas à chaque liste, et MEGA ne voit pas une connexion par commande.

**Transferts suivis chez le serveur (même jour).** Hors d'un terminal, le client `mega-put` n'écrit aucune barre (seul le journal du serveur la contient) : un envoi de 11 Go est resté muet, puis Fil l'a cru échoué alors que le serveur continuait. `get` et `put` partent donc en file (`-q --print-tag-at-start`) ; Fil lit le numéro (« Upload started: Tag = 42 »), puis interroge chaque seconde `mega-transfers --show-completed --output-cols=TAG,PROGRESS,STATE --col-separator=|` ([`MegaProvider.transfer`](../Sources/Fil/Transfer/MEGA/MegaProvider.swift)) : le pourcentage devient la progression, `COMPLETED` termine, `FAILED` et `CANCELLED` échouent avec une phrase. Un transfert sorti de la liste est jugé à l'arrivée (taille distante ou locale). Annuler dans Fil annule chez le serveur (`transfers -c`). Toujours à la connexion, `update --auto=off` : la mise à jour automatique de MEGAcmd lançait un processus fils du serveur, resté coincé avec sa prise (vu en usage réel : « deux serveurs »).

**Téléchargements retrouvés par leur dossier d'arrivée (2026-12-01).** `mega-get` n'accepte pas `--print-tag-at-start` dans MEGAcmd 2.8.0 : le serveur répondait « Invalid argument », le client ne disait rien, et tout téléchargement MEGA échouait avant de commencer (vu en usage réel sur une vidéo de 6,69 Go). `get` part donc en file avec `-q` seul, et Fil le retrouve dans `mega-transfers` par la colonne `DESTINYPATH`, qui contient son dossier caché `.fil-mega-<UUID>` ([`MegaProvider.Follow`](../Sources/Fil/Transfer/MEGA/MegaProvider.swift)). Le chemin d'arrivée vient en dernière colonne : un nom peut contenir `|`. Une erreur muette de MEGAcmd renvoie maintenant vers son journal.

**Limites connues.** `mega-login` reçoit le mot de passe en argument, une seule fois, quand MEGAcmd n'a pas de session. Pas de reprise d'un transfert.

## 2026-11-23 · Fenêtre sans barre de titre grise, quatre modes de plus

**Décision.** La fenêtre principale prend `.windowStyle(.hiddenTitleBar)` ([`FilApp`](../Sources/Fil/App/FilApp.swift)) : plus de bande grise ni de titre « Fil », la barre latérale et la page montent jusqu'au bord, les feux tricolores flottent sur `groundSunk`. [`WindowChrome`](../Sources/Fil/Views/WindowChrome.swift) règle le fond de la `NSWindow` sur `Palette.ground` (vu pendant un redimensionnement) et garde la barre de titre transparente ; le filet entre barre latérale et page ignore la zone sûre pour aller jusqu'en haut. La bande de 28 pt sous les feux reste vide et sert à déplacer la fenêtre. Les modes proposés le 2026-11-22 entrent dans [`ThemeID`](../Sources/Fil/Model/ThemeID.swift) et [`PaletteSet`](../Sources/Fil/Design/Theme.swift) : Ardoise, Lin, Mousse et Prune, valeurs reprises telles quelles de `docs/propositions/themes/index.html`, vérifiées par `ThemeContrastTests` en clair et en sombre. [`ThemePicker`](../Sources/Fil/Design/Components.swift) passe en grille pour tenir sept modes.

**Pourquoi.** La barre de titre système était le seul élément de la fenêtre qui ne suivait pas le mode : gris neutre au-dessus d'un ciel pâle, ou d'un ambre en Veilleuse. Les quatre modes étaient chiffrés et vérifiés, il ne manquait que de les brancher.

## 2026-11-22 · Modes graphiques : Défaut, Veilleuse, Net

**Décision.** Les couleurs viennent d'un seul endroit, [`PaletteSet`](../Sources/Fil/Design/Theme.swift) : dix-sept jetons en paires clair/sombre, en sRGB hexadécimal, un jeu par mode. Les modes sont [`ThemeID`](../Sources/Fil/Model/ThemeID.swift) (`defaut`, `veilleuse`, `net`), valeur pure retenue par [`Preferences.theme`](../Sources/Fil/Model/ConnectionStore.swift) sous `fil.theme` ; une valeur inconnue retombe sur Défaut. [`Palette`](../Sources/Fil/Design/Palette.swift) garde ses noms : chaque couleur est dynamique sur l'apparence et sur `ThemeSelection.current` (verrou, lu au dessin, éventuellement hors du fil principal), que pose `AppModel.theme`. Changer de mode reconstruit la racine des vues (`.id(model.theme)` dans `RootView`, `SettingsView`, `MobileRootView`) ; l'état vit dans le modèle. Trois jetons s'ajoutent : `success` (transfert terminé), `progress` (`ThinProgress`) et `selection` (ligne choisie, dessinée par `ThemedRowView` dans [`FileTable`](../Sources/Fil/Views/FileTable.swift) au lieu de l'accent de macOS). Le choix se fait dans les réglages (Mac : section « Apparence », [`ThemePicker`](../Sources/Fil/Design/Components.swift) ; iOS : menu « Apparence » de la liste des connexions), et s'applique tout de suite. La lettre d'une [`ProtocolBadge`](../Sources/Fil/Design/Components.swift) inactive passe en `accentInk` : `onAccent` sur `accentWash` tombait à 1,36:1 en sombre.

**Pourquoi.** Veilleuse sert le moment d'usage (3 h du matin : peu de bleu, rien qui éblouit), Net l'accessibilité (texte au-delà de 7:1). [`ThemeContrastTests`](../Tests/FilTests/ThemeTests.swift) vérifie chaque paire lisible de chaque mode en clair et en sombre. Défaut garde ses valeurs et quatre écarts connus en clair (`inkFaint` sur `surface` et `groundSunk`, `accentInk` sur `groundSunk`, le bouton principal contre le fond), nommés dans le test ; un « Défaut AA » reste à décider (voir `docs/propositions/themes/`). Les autres modes proposés (Ardoise, Lin, Mousse, Prune) s'ajoutent sans toucher à l'architecture.

**Conséquence.** Défaut était construit en `calibratedRed` sur Mac et en sRGB sur iOS ; il est désormais en sRGB partout, d'où un léger décalage de teinte sur Mac, et des contrastes calculés qui correspondent à l'écran.

## 2026-11-22 · Icône : le fil d'Ariane remplace la bobine

**Décision.** L'icône est une seule ligne à l'accent (`#3866B3`) qui traverse une tuile pâle d'un bord à l'autre en faisant une boucle, le *l* cursif de « fil ». Grille macOS : toile 1024, tuile squircle de 824, ombre douce. Sources dans `Support/Icon/` : `Fil.svg` (64 px et plus), `Fil-small.svg` (16 et 32 px, trait épaissi, sans boucle), `Fil-iOS.svg` (carré plein bord, iOS pose le masque). [`Tools/icon.sh`](../Tools/icon.sh) régénère `Fil.icns`, `Fil-1024.png` et l'AppIcon iOS : Quick Look rend les SVG avec leur ombre, [`Tools/render-icon.swift`](../Tools/render-icon.swift) réduit chaque taille et retire l'alpha pour iOS. `fil-mark.svg` (la bobine seule) est retiré. Remplace la décision du 2026-10-16 ; les pistes écartées restent dans `docs/propositions/logo/`.

**Pourquoi.** La bobine sur ciel et colline disait l'objet, pas le geste, et devenait une tache à 16 px. Un trait plein dans du vide dit le nom, l'action (d'un bord à l'autre) et le ton de l'interface, où un seul élément porte la couleur. À 16 px il reste une courbe épaisse qui monte, lisible dans la barre latérale du Finder.

## 2026-11-20 · Signature stable pour le trousseau

**Décision.** [`Tools/bundle.sh`](../Tools/bundle.sh) signe `Fil.app` avec `FIL_SIGN_IDENTITY` si défini, sinon avec la première identité « Apple Development » du trousseau, et ne retombe en ad hoc qu'à défaut (avec un avertissement). Aucun entitlement, aucun profil : la signature sert seulement à donner une exigence désignée stable (`identifier "com.fil.app" and … certificate leaf[subject.CN] = "Apple Development: …"`). [`KeychainStore`](../Sources/Fil/Transfer/KeychainStore.swift) ne change pas.

**Pourquoi.** En ad hoc, l'exigence désignée est l'empreinte du binaire : chaque recompilation devenait une « autre » application pour le trousseau, qui redemandait le mot de passe de session à chaque lecture d'un secret, même après « Toujours autoriser ». Avec une identité stable, « Toujours autoriser » une dernière fois suffit pour tous les builds suivants. Le trousseau « protection des données » (`kSecUseDataProtectionKeychain`) éviterait toute question, mais demande un groupe d'accès signé par profil de provisionnement : trop lourd pour SwiftPM seul.

## 2026-10-30 · Transferts plus rapides, application plus légère

**Décision.** Les fichiers d'un dossier partent à plusieurs à la fois : [`TransferRunner.forEach`](../Sources/Fil/Transfer/TransferRunner.swift) en mène autant que [`RemoteFileProvider.parallelFiles`](../Sources/Fil/Transfer/RemoteFileProvider.swift) le permet (FTP et FTPS 3, SFTP 4 sur son canal unique, WebDAV 4 comme `httpMaximumConnectionsPerHost`, Proton Drive et les autres 1). Chaque fichier garde sa reprise, son nom temporaire et son contrôle ; [`ByteTally`](../Sources/Fil/Transfer/TransferRunner.swift) additionne l'avancée des fichiers en vol. Un serveur qui refuse une connexion de plus (réponse FTP 421, nouveau cas [`ProviderError.connectionLimit`](../Sources/Fil/Transfer/RemoteFileProvider.swift), reprenable) ne fait pas échouer le transfert : le fichier retourne dans la file et on continue avec un ouvrier de moins ; seul le dernier fait remonter l'erreur. En FTP, les connexions de transfert restent ouvertes 15 s entre deux fichiers ([`IdleHandles`](../Sources/Fil/Transfer/FTP/FTPProvider.swift), 4 au plus, seulement après un succès) : le fichier suivant part sans nouvelle connexion, ni login, ni négociation TLS. libcurl reçoit des tampons de 512 Kio (réception) et 2 Mio (envoi), et ses rappels lisent et écrivent directement sur le descripteur du fichier ([`CurlHandle.perform`](../Sources/Fil/Transfer/FTP/Curl.swift)), sans `Data` par bloc.

**Légèreté.** Au repos, plus rien ne se redessine chaque seconde : le résumé et les lignes du plateau ([`TransfersTray`](../Sources/Fil/Views/TransfersTray.swift)) ne s'actualisent que pendant un transfert, et la barre indéterminée ([`ThinProgress`](../Sources/Fil/Design/Components.swift)) se limite à 30 images par seconde. En release, [`Tools/bundle.sh`](../Tools/bundle.sh) retire les symboles locaux (`strip -x`) : le binaire passe de 3,7 à 1,8 Mo. Les rapports de plantage gardent les symboles globaux.

**Pourquoi.** Le cas réel est le déploiement d'un site sur un FTP mutualisé : des centaines de petits fichiers, où chaque fichier payait une connexion, un login et souvent une négociation TLS. Contre les serveurs locaux d'intégration (latence quasi nulle), 150 fichiers de 8 Ko passent de 0,17 à 0,06 s en FTP et de 0,38 à 0,14 s en FTPS ; sur un vrai serveur, chaque aller-retour économisé pèse davantage. Les gros fichiers en local ne bougent pas (FTPS reste limité par le chiffrement, vers 490 Mo/s) : les grands tampons servent les liens rapides et lointains.

**Limites connues.** Deux transferts de dossier FTP en même temps peuvent ouvrir jusqu'à sept connexions (3 + 3 + navigation) : un hébergeur plus strict les réduit par `connectionLimit`, mais un serveur qui refuse autrement (connexion coupée sans 421, `530`) fera échouer le fichier, que « Réessayer » reprendra.

## 2026-10-29 · Clé ou certificat qui a changé : un geste explicite, ancien et nouveau côte à côte

**Décision.** Un serveur approuvé qui présente autre chose n'est plus une impasse. [`ProviderError.hostKeyChanged`](../Sources/Fil/Transfer/RemoteFileProvider.swift) et `certificateChanged` portent ce que le serveur présente maintenant (`presented`) : [`SFTPProvider`](../Sources/Fil/Transfer/SFTP/SFTPProvider.swift) relève ses clés par `HostKeyDiscovery` (sans s'authentifier), [`FTPProvider`](../Sources/Fil/Transfer/FTP/FTPProvider.swift) lit le certificat par `CertificateReader`, [`WebDAVProvider`](../Sources/Fil/Transfer/WebDAV/WebDAVProvider.swift) a déjà vu le sien. Sans `presented`, le refus reste un refus. [`AppModel`](../Sources/Fil/App/AppModel.swift) en fait une phase `.confirming` avec les nouveaux cas [`TrustRequest.hostKeyReplacement`](../Sources/Fil/Model/Trust.swift) et `certificateReplacement`. [`TrustView`](../Sources/Fil/Views/TrustView.swift) montre « Avant » et « Maintenant » ; **Entrée annule**, remplacer demande un clic sur « Remplacer l'approbation et se connecter » (le seul bouton plein de la page). Remplacer une clé passe par [`FilKnownHosts.replace(with:)`](../Sources/Fil/Transfer/Trust/TrustStores.swift) (retire les lignes de Fil du même hôte et du même type, ajoute les nouvelles) ; remplacer un certificat enregistre le nouveau, repointe la connexion et retire l'ancien fichier PEM si plus personne ne s'en sert. L'ancienne clé est retrouvée dans le fichier de Fil puis dans `~/.ssh/known_hosts` et `/etc/ssh/ssh_known_hosts` ([`previousKeys`](../Sources/Fil/Transfer/Trust/TrustStores.swift)), y compris sous forme condensée (`|1|…`, HMAC-SHA1 recalculé).

**Pourquoi.** Après un renouvellement légitime, « Oublier » ou éditer `known_hosts` à la main était le seul chemin : à 3 h du matin, on contournait Fil. Comparer les deux empreintes à l'écran, sans se connecter ni envoyer de mot de passe, est le geste que ferait un administrateur prudent. Le `known_hosts` de l'utilisateur n'est jamais modifié : un test d'intégration contre un vrai `sshd` vérifie que la clé ajoutée dans le fichier de Fil suffit à `ssh` même quand une ancienne ligne périmée subsiste dans celui de l'utilisateur.

**Limites connues.** Si l'ancienne clé n'est dans aucun fichier lisible, « Avant » le dit au lieu d'inventer. Un rebond (`ProxyJump`) montre toujours plusieurs clés ensemble.

## 2026-10-29 · Relancer un transfert qui n'avance plus

**Décision.** [`TransferQueue.restart(_:now:)`](../Sources/Fil/Transfer/TransferQueue.swift) coupe un transfert dont rien n'avance depuis `TransferItem.stallDelay` et le remet en file aussitôt, sans effacer ses partiels : l'annulation passe par la même tâche, mais `finish` la traite comme une interruption reprenable puis appelle `retry`. Le bouton « Relancer » n'apparaît que pour un transfert bloqué (`canRestart`), à côté d'« Annuler », sur Mac et sur iOS. Ne s'applique pas à un téléchargement promis à une autre application. « Annuler » pendant une relance l'emporte.

**Aussi.** Renommer un chemin que touche un transfert en cours (le fichier, un dossier qui le contient ou qu'il contient) est refusé avec une raison ([`activeTransfer(touching:on:)`](../Sources/Fil/Transfer/TransferQueue.swift)). La reprise d'un téléchargement compare désormais aussi la date du fichier distant ([`LocalPartial.remoteModified`](../Sources/Fil/Transfer/TransferLedger.swift)) : un fichier réécrit à la même taille repart de zéro. Sans date fournie par le serveur, la taille décide seule, comme avant.

**Pourquoi.** « Annuler » effaçait le partiel : devant un transfert figé de 8 Go, c'était perdre des heures. Une date relevée par listing coûte un aller-retour, mais seulement à la reprise.

## 2026-10-29 · Distribution : script de release, rien d'embarqué

**Décision.** [`Tools/release.sh`](../Tools/release.sh) construit en release hors dossier synchronisé, signe avec une identité « Developer ID Application » (`FIL_SIGN_IDENTITY`) et le runtime renforcé, vérifie la signature, soumet à `notarytool` (`FIL_NOTARY_PROFILE`, identifiants dans le trousseau, jamais dans le dépôt), agrafe le ticket, contrôle avec `spctl` puis produit `Fil-<version>.zip` par `ditto --noextattr --norsrc`. Il refuse une identité qui n'est pas Developer ID et un dossier de sortie qui ressemble à un dossier synchronisé. Aucun fichier d'entitlements : la libcurl du système et `/usr/bin/ssh` ne demandent rien de plus sous le runtime renforcé. L'identifiant de bundle (`com.fil.app`) n'est pas changé ici.

**Non vérifié.** Le script n'a pas été exécuté de bout en bout : cette machine n'a qu'une identité « Apple Development » et aucun profil de notarisation. Seuls ses garde-fous ont été essayés.

## 2026-10-25 · Survol du bouton principal

**Décision.** `AccentButtonStyle` répond au survol par un filet d'encre d'accent, sans changer la couleur de fond. L'écran de connexion Proton Drive a son propre chapeau et propose `/my-files` comme dossier.

**Pourquoi.** Sur Mac, le seul bouton plein de l'écran restait inerte sous le pointeur. Le filet confirme la cible tout en gardant le calme de la palette.

## 2026-10-19 · Téléchargement de dossiers Proton en une commande

**Décision.** `DirectoryDownloadProvider` permet à `TransferRunner` de confier un dossier entier au moteur Proton après inventaire. Une commande `filesystem download` remplace les lancements successifs par fichier ; le CLI conserve sa session et gère ses transferts internes. Les octets écrits dans le dossier temporaire sont relevés toutes les 500 ms pour la progression, fichiers seuls compris. L'inventaire et les tailles connues sont vérifiés avant placement dans le dossier réservé par Fil.

**Validation.** Le test réel d'aller-retour couvre aussi cette branche via `TransferRunner.download`. Le gain de débit sur les dossiers de photos reste à mesurer ; cette modification supprime le coût de démarrage du CLI par fichier. Un dossier interrompu dans cette branche repart du début.

## 2026-10-19 · Envois Proton conformes au contrat de transfert

**Correction.** `ProtonDriveProvider.upload` utilise `--file-conflict-strategy create-new-revision` (CLI 0.9.0) et une copie locale temporaire portant le nom distant demandé, notamment `.filpart`. Le CLI conserve le nom local lors de l'envoi. Le remplacement passe par `moveReplacing`, avec mise à l'écart de l'ancienne version avant renommage. La suppression utilise `filesystem trash` : `delete` est réservé aux éléments déjà dans la corbeille. Les téléchargements utilisent également un dossier temporaire isolé avant placement à la destination exacte de Fil.

**Validation.** `FIL_TEST_PROTON_WRITE=1 swift test --filter ProtonDriveTests/testRealUploadReplacementAndDownload` crée un dossier dédié, envoie et remplace un fichier avec un nom distinct de sa source, vérifie le listing et la taille déchiffrée, compare les octets téléchargés, puis met le dossier à la corbeille. Test réussi avec le CLI installé.

## 2026-10-19 · Arguments et lecture du CLI Proton

**Correction.** `ProtonDriveProvider` place `--json` après `filesystem list` : en tête, le CLI 0.9.0 répond `Command not found`, ce qui était faussement traduit en dossier absent. Le listing est un tableau JSON avec `name.value` et `activeRevision.claimedSize` (taille déchiffrée). `ProcessRunner.runCapturingOutput` vide stdout et stderr pendant l'exécution pour éviter de bloquer sur un tube plein.

**Validation.** `ProtonDriveTests` couvre ces formats, le diagnostic et les sorties volumineuses. Avec `FIL_TEST_PROTON=1`, il vérifie aussi connexion et listing réels via le fournisseur Swift, avec la session locale existante.

## 2026-10-09 · Accent bleu pastel

**Décision.** La famille visuelle principale passe du pastel forêt au bleu pastel froid : fond bleu-gris très léger, accent bleu poudre, encre bleu ardoise.

**Pourquoi.** Le bleu correspond mieux à un outil de connexion et de transfert, tout en gardant la douceur, le contraste mesuré et la sobriété de Rushes. Les signaux d'erreur et d'attention restent indépendants de l'accent.

## 2026-10-09 · Socle SwiftPM sans dépendance

**Décision.** Le premier socle utilise uniquement les frameworks Apple disponibles et SwiftPM, sans bibliothèque réseau tierce.

**Pourquoi.** La performance, le modèle de sécurité et les licences des bibliothèques FTP/SFTP doivent être mesurés avant d'être figés. Les protocoles sont donc abstraits dès maintenant, sans prétendre que les adaptateurs sont déjà implémentés.

## 2026-10-09 · Nom de travail : Fil

**Décision.** Le produit s'appelle Fil dans le code jusqu'à décision contraire.

**Pourquoi.** Nom court, français, lié au lien entre l'utilisateur et ses fichiers. Le nom peut être remplacé sans modifier le modèle réseau.

## 2026-10-09 · kDrive via WebDAV en premier

**Décision.** `KDriveProvider` ne sera spécialisé qu'après validation des limites WebDAV de kDrive.

**Pourquoi.** Cela réduit le code spécifique et permet de livrer kDrive avec le même moteur que les autres serveurs WebDAV. Une API native ne sera justifiée que par une fonction indisponible ou une différence de performance mesurée.

## 2026-10-09 · Proton Drive derrière un adaptateur de processus

**Décision.** L'intégration Proton Drive commence par un fournisseur qui encapsule le CLI officiel, avec détection et diagnostic explicites.

**Pourquoi.** Le CLI est la surface publique annoncée par Proton, mais sa stabilité et ses capacités doivent être vérifiées avant d'en faire une dépendance de compilation. L'adaptateur pourra être remplacé par une API native sans contaminer les vues.

## 2026-10-12 · FTP et FTPS par la libcurl de macOS

**Décision.** FTP et FTPS passent par la libcurl livrée avec macOS, via la cible C minimale `CCurl` (`Sources/CCurl/`), enveloppée par [`CurlHandle`](../Sources/Fil/Transfer/FTP/Curl.swift) et [`FTPProvider`](../Sources/Fil/Transfer/FTP/FTPProvider.swift). FTPS explicite (`AUTH TLS`) sur tout port sauf 990, implicite sur 990. `MLSD` d'abord, repli définitif sur `LIST` (Unix et IIS) si le serveur le refuse.

**Pourquoi.** Network.framework ne sait pas passer une connexion existante en TLS (`AUTH TLS`) ni réutiliser la session TLS du canal de contrôle sur le canal de données, ce que vsftpd et ProFTPD exigent par défaut. libcurl le fait, gère passif/EPSV, et fait partie du système : rien n'est embarqué, aucune licence à suivre. Le benchmark « bibliothèque C contre Swift pur » prévu dans `RESTART.md` est tranché par cette impossibilité technique, pas par la vitesse.

## 2026-10-12 · SFTP par OpenSSH et un protocole SFTP écrit en Swift

**Décision.** [`SFTPProvider`](../Sources/Fil/Transfer/SFTP/SFTPProvider.swift) lance `/usr/bin/ssh -s … sftp` et parle lui-même le protocole SFTP version 3 ([`SFTPPacket.swift`](../Sources/Fil/Transfer/SFTP/SFTPPacket.swift), [`SFTPChannel`](../Sources/Fil/Transfer/SFTP/SFTPChannel.swift)). Lectures et écritures sont pipelinées (64 blocs de 32 Kio en vol). Le canal se rouvre seul s'il est tombé.

**Pourquoi.** Aucune bibliothèque SSH à embarquer ni à auditer. L'utilisateur garde ses clés, son agent, `~/.ssh/config` (alias, `ProxyJump`) et son `known_hosts`. Parler SFTP soi-même plutôt que piloter le client `sftp` donne des listings exacts (attributs binaires, pas de texte à deviner), la progression et l'annulation. Limite connue : incompatible avec la sandbox App Store en l'état.

## 2026-10-12 · Mot de passe SSH par `SSH_ASKPASS` et le Keychain

**Décision.** Fil sert d'assistant `SSH_ASKPASS` : `ssh` relance le binaire de Fil avec la question en argument, et [`Askpass`](../Sources/Fil/Transfer/SFTP/SSHCommand.swift) relit le mot de passe dans le Keychain d'après l'identifiant de connexion (`FIL_ASKPASS_CONNECTION`). Seules les questions de mot de passe ou de phrase de passe reçoivent une réponse ; toute autre question est refusée.

**Pourquoi.** Le secret ne passe ni par les arguments (visibles dans `ps`), ni par l'environnement, ni par un fichier. Il reste dans le Keychain, conformément à la règle des secrets. Vérifié de bout en bout avec une clé protégée par phrase de passe.

## 2026-10-12 · Empreintes SSH : mémorisées à la première connexion, refusées si elles changent

**Décision.** `StrictHostKeyChecking=accept-new` ([`SSHCommand.arguments`](../Sources/Fil/Transfer/SFTP/SSHCommand.swift)). Une empreinte changée bloque la connexion avec une raison lisible ([`ProviderError.hostKeyChanged`](../Sources/Fil/Transfer/RemoteFileProvider.swift)).

**Pourquoi.** Sans terminal, `ssh` ne peut pas demander de confirmation ; refuser toute première connexion rendrait SFTP inutilisable. `accept-new` protège contre l'usurpation après la première rencontre, ce que font la plupart des clients graphiques. Afficher l'empreinte avant de l'accepter est dans `NEXT.md`.

## 2026-10-12 · Certificats : la seule validation de macOS, sans exception

**Décision.** FTPS et WebDAV refusent tout certificat que macOS ne reconnaît pas ([`ProviderError.certificateUntrusted`](../Sources/Fil/Transfer/RemoteFileProvider.swift)). WebDAV ne parle que HTTPS. Aucune case « faire confiance quand même ».

**Pourquoi.** Une exception silencieuse expose le mot de passe au premier intermédiaire venu. L'épinglage explicite d'un certificat auto-signé (NAS) est prévu dans `NEXT.md`, avec confirmation de l'empreinte.

## 2026-10-12 · Contrat `RemoteFileProvider` révisé

**Décision.** [`RemoteFileProvider`](../Sources/Fil/Transfer/RemoteFileProvider.swift) : `connect()` renvoie le dossier de départ, `download` et `upload` rendent compte de la progression, `makeDirectory` est ajouté, `delete` est récursif pour un dossier. L'annulation passe par l'annulation de la tâche Swift. Un lien symbolique n'est jamais suivi pour supprimer ni pour parcourir ([`RemoteFile.isSymbolicLink`](../Sources/Fil/Model/Remote.swift)).

**Pourquoi.** L'interface a besoin de savoir où commencer, de montrer une progression et de créer des dossiers. Suivre un lien lors d'une suppression récursive effacerait le contenu de sa cible : le risque est trop grave pour être laissé à chaque fournisseur.

## 2026-10-12 · Une page par phase, les transferts à côté

**Décision.** [`Phase`](../Sources/Fil/Model/Phase.swift) remplace `ConnectionPhase` : `choosing`, `connecting`, `browsing`, `failed`. L'échec s'affiche sur la page de réglage, avec la raison au-dessus du bouton, pour corriger sans détour. Les transferts ne sont pas une phase : ils vivent dans un plateau visible partout ([`TransferQueue`](../Sources/Fil/Transfer/TransferQueue.swift)), continuent après « Fermer la connexion » et après la fermeture de la fenêtre. Quitter avec des transferts en cours demande confirmation.

**Pourquoi.** À 3 h du matin : choisir, voir, lancer, fermer la fenêtre. Le transfert ne doit pas retenir l'utilisateur sur une page.

## 2026-10-12 · Favoris versionnés

**Décision.** [`ConnectionStore`](../Sources/Fil/Model/ConnectionStore.swift) écrit une enveloppe versionnée (`fil.favorites`, version 2) avec la dernière connexion utilisée, présélectionnée au lancement. La version 1 (`fil.connections.v1`, tableau nu) est migrée une fois puis effacée. Le décodage tolère les champs absents.

**Pourquoi.** Pouvoir faire évoluer le format sans perdre les favoris existants.

## 2026-10-12 · Noms envoyés en Unicode composé (NFC)

**Décision.** Les noms de fichiers envoyés au serveur sont normalisés en NFC ([`LocalNaming.remoteName`](../Sources/Fil/Transfer/LocalNaming.swift)).

**Pourquoi.** macOS fournit des noms décomposés (`e` + accent). Un serveur Linux les conserve tels quels et affiche alors deux « été » différents. Constaté dans les journaux du serveur WebDAV de test.

## 2026-10-12 · Jetons visuels complétés

**Décision.** Ajout de [`TypeScale`](../Sources/Fil/Design/TypeScale.swift), [`Radius` et `Spacing`](../Sources/Fil/Design/Radius.swift), et dans [`Palette`](../Sources/Fil/Design/Palette.swift) de `accentWash`, `alertWash` et `caution` (avertissement « FTP non chiffré », ni alarme ni accent). `alert` devient adaptatif : même teinte en clair, plus lisible en sombre.

**Pourquoi.** `CLAUDE.md` annonçait `TypeScale` et `Radius` sans qu'ils existent ; les vues codaient les tailles en dur.

## 2026-10-12 · Paquet .app de développement

**Décision.** [`Support/Info.plist`](../Support/Info.plist) et `Tools/bundle.sh` produisent un `Fil.app` signé ad hoc, identifiant provisoire `com.fil.app`. `swift run Fil` reste la voie normale de développement.

**Pourquoi.** Un exécutable nu n'a ni icône de Dock stable, ni identité pour le trousseau, ni identifiant pour les outils d'accessibilité. L'identifiant définitif sera fixé avant toute distribution.

## 2026-10-12 · Proton Drive affiché mais bloqué

**Décision.** Proton Drive reste dans la liste, marqué « bientôt », et la connexion est bloquée avec une raison lisible ([`RemoteProtocol.unavailableReason`](../Sources/Fil/Model/Remote.swift)).

**Pourquoi.** Aucun faux transfert présenté comme réel. Le CLI officiel doit être validé avant d'écrire l'adaptateur.

## 2026-10-19 · Proton Drive via le CLI officiel téléchargé par Fil

**Décision.** Sur macOS, Fil utilise le CLI officiel Proton Drive 0.9.0 comme fournisseur de fichiers. Il cherche d'abord une installation existante, puis télécharge le binaire correspondant à l'architecture depuis Proton, vérifie son SHA-512 et le conserve dans `Application Support/Fil/ProtonDrive`. L'exécution passe directement par `Process`, sans shell ni secret dans les arguments.

**Pourquoi.** Proton Drive ne fournit pas de WebDAV public et son SDK n'est pas encore destiné aux intégrations tierces de production. Cette approche garde le chiffrement, la session Keychain et la logique de service dans le composant officiel, tout en présentant le même contrat `RemoteFileProvider` au reste de Fil.

## 2026-10-12 · Serveurs de test locaux

**Décision.** `Tools/test-servers.sh` lance sshd (non root), l'Apache de macOS avec mod_dav et pyftpdlib (FTP, FTP sans MLSD, FTPS) dans le dossier temporaire de l'utilisateur (`$TMPDIR/fil-test-servers`, hors de `.build` que `swift package clean` efface). pyftpdlib est installé dans un environnement Python isolé, jamais dans le système ni dans l'application. `Tools/integration-tests.sh` les lance, exécute `IntegrationTests` et les arrête.

**Pourquoi.** Les fournisseurs ne sont crédibles qu'éprouvés contre de vrais serveurs, erreurs comprises. Sans ces serveurs, les tests d'intégration sont ignorés : `swift test` reste rapide et autonome.

## 2026-10-13 · Envoi atomique : nom temporaire puis renommage

**Décision.** Tout fichier envoyé arrive d'abord sous `nom.filpart` ([`RemotePath.partialSibling`](../Sources/Fil/Model/Remote.swift)) et n'est renommé qu'une fois complet ([`TransferRunner.uploadFile`](../Sources/Fil/Transfer/TransferRunner.swift)). Au-delà de 4 Mio, ou après une reprise, la taille reçue par le serveur est vérifiée avant de renommer ; en dessous, la réponse de fin de transfert du serveur suffit, pour ne pas ajouter des allers-retours à chaque petit fichier. Un renommage qui refuse d'écraser (certains serveurs FTP, SFTP sans `posix-rename`) passe par [`moveReplacing`](../Sources/Fil/Transfer/RemoteFileProvider.swift) : l'ancien fichier est mis de côté en `.filbak`, le nouveau prend sa place, puis l'ancien est supprimé ; si le nouveau ne peut pas être placé, l'ancien est rendu.

**Pourquoi.** Envoyer directement sous le nom final laissait, après une coupure, un `index.html` à moitié écrit servi tel quel aux visiteurs. Avec le nom temporaire, la version en ligne est l'ancienne ou la nouvelle entière, jamais un morceau.

**Repli.** Un compte qui refuse le renommage (dépôt seul) ferait échouer tous les envois. Fil le détecte, renvoie directement sous le nom final, l'indique dans le plateau (« envoi direct : ce serveur refuse le renommage ») et s'en souvient pour la session ([`UploadPolicy`](../Sources/Fil/Transfer/TransferRunner.swift)). Ce repli est non atomique, et le dit.

## 2026-10-13 · Reprise des transferts : dans la session, sur ce que Fil a écrit lui-même

**Décision.** « Réessayer » reprend où le transfert s'est arrêté, grâce à un registre par transfert ([`TransferLedger`](../Sources/Fil/Transfer/TransferLedger.swift)). Fil ne reprend **que** ce qu'il sait avoir écrit pendant cette session. Un envoi ne reprend que si la source locale n'a changé ni de taille ni de date ; un téléchargement que si la taille distante n'a pas bougé. Un `.filpart` inconnu (autre session, autre outil) n'est jamais complété. Après une coupure (réseau, délai), le partiel est gardé ; après un refus du serveur ou une annulation, il est effacé. Les partiels locaux disparaissent à la fermeture de Fil. Un dossier repris réutilise son dossier local et saute les fichiers déjà terminés.

**Pourquoi.** Compléter un vieux `.filpart` du même nom, puis le publier par renommage, serait une corruption silencieuse : taille juste, contenu faux. La reprise est un gain de confort ; elle ne doit jamais coûter de l'intégrité. Limite connue : un fichier distant réécrit à la même taille entre deux essais n'est pas détecté (la taille est le seul témoin que FTP et SFTP donnent partout).

## 2026-10-13 · Contrat des fournisseurs : taille, renommage, décalage de reprise

**Décision.** [`RemoteFileProvider`](../Sources/Fil/Transfer/RemoteFileProvider.swift) gagne `size(of:)`, `move(_:to:)`, `canResumeUploads`, et un paramètre `resumingAt` sur `download` et `upload`. La progression est toujours comptée depuis le début du fichier, reprise comprise. Chaque protocole : FTP `SIZE` / `RNFR`+`RNTO` / `REST` et `APPE` ; SFTP `STAT` / `posix-rename@openssh.com` (repli `RENAME`) / lectures et écritures à décalage explicite ; WebDAV `HEAD` / `MOVE` avec `Overwrite: T` / `Range` (repli à zéro si le serveur répond 200 ou 416), sans reprise d'envoi puisqu'un `PUT` n'est pas reprenable.

**Pourquoi.** Le contrat porte seul ce que la logique de transfert doit pouvoir demander, sans qu'aucun type de bibliothèque ne le traverse.

## 2026-10-13 · Piège libcurl : une reprise d'envoi ne saute pas le début de la source

**Décision.** [`FTPProvider.upload`](../Sources/Fil/Transfer/FTP/FTPProvider.swift) positionne lui-même la lecture au décalage avant de lancer libcurl.

**Pourquoi.** Vérifié avec un programme C minimal contre un vrai serveur (libcurl 8.7) : en reprise, libcurl envoie `APPE` et retranche le décalage de la taille annoncée, mais lit la source depuis son début. Résultat : le fichier a la bonne taille et le mauvais contenu, sans aucune erreur. Le test d'intégration compare les octets pour ce motif précis.

## 2026-10-13 · Proposition de passer en FTPS

**Décision.** Une fois connecté en FTP, Fil sonde en arrière-plan, sur une connexion à part, si le serveur accepte FTPS ([`FTPSProbe`](../Sources/Fil/Transfer/FTP/FTPSProbe.swift)). Il propose le passage seulement si la connexion chiffrée s'ouvre, que macOS reconnaît le certificat **et** qu'un listing du dossier de départ passe. La proposition est une bannière sur la page fichiers, avec deux liens : « Passer en FTPS » (change le protocole, enregistre, rouvre) et « Ne plus proposer » (mémorisé par connexion, [`RemoteConnection.ftpsOfferDismissed`](../Sources/Fil/Model/Remote.swift)). Pas de sonde pour le port 990 ni pour un protocole autre que FTP.

**Pourquoi.** Le FTP simple envoie mot de passe et fichiers en clair. Proposer FTPS pour que la connexion suivante échoue serait pire que de se taire, d'où l'exigence du listing et du certificat valide. Un certificat non reconnu ne déclenche rien : le basculement échouerait.

**Limite assumée.** La connexion qui déclenche la sonde est déjà ouverte en clair : l'utilisateur a choisi FTP, Fil ne change pas de protocole à sa place ni ne retarde la connexion. La proposition protège les suivantes.

## 2026-10-13 · Les serveurs de test ne vivent plus dans `.build`

**Décision.** `Tools/test-servers.sh` garde son état dans `$TMPDIR/fil-test-servers` et sait arrêter des serveurs dont le fichier PID a disparu.

**Pourquoi.** `swift package clean` efface `.build/` sans arrêter les serveurs : ils restaient orphelins sur leurs ports.

## 2026-10-13 · Serveur SSH inconnu : on montre l'empreinte, on ne l'accepte plus en silence

**Décision.** `ssh` tourne en `StrictHostKeyChecking=yes` ([`SSHCommand.arguments`](../Sources/Fil/Transfer/SFTP/SSHCommand.swift)). Quand le serveur est inconnu, [`HostKeyDiscovery`](../Sources/Fil/Transfer/Trust/CertificateReader.swift) relève sa clé par une connexion d'essai vers un `known_hosts` jetable, avec `PreferredAuthentications=none` : aucun identifiant ne part. L'utilisateur voit l'empreinte sur une page à part ([`TrustView`](../Sources/Fil/Views/TrustView.swift), phase `Phase.confirming`) ; s'il accepte, la clé est écrite dans le fichier de Fil, puis la connexion se fait pour de bon, toujours en mode strict.

**Pourquoi.** `accept-new` mémorisait la première clé vue sans rien demander : c'est exactement le moment où une usurpation passe. La connexion d'essai passe par `ssh` lui-même, donc alias, `ProxyJump`, port et `~/.ssh/config` sont respectés, et la clé relevée est celle qu'il présentera ensuite. La clé enregistrée est celle dont l'empreinte a été affichée, pas une seconde lecture.

**Où vit la confiance.** Dans `~/Library/Application Support/Fil/known_hosts` ([`FilKnownHosts`](../Sources/Fil/Transfer/Trust/TrustStores.swift)), passé à `ssh` en `GlobalKnownHostsFile` : lu en plus de `~/.ssh/known_hosts`, jamais écrit par `ssh` (`UpdateHostKeys=no`). Fil n'écrit rien dans `~/.ssh`, et ce qu'il approuve s'efface en supprimant un fichier. Les serveurs déjà acceptés par l'ancien mode restent connus : leur clé est dans `~/.ssh/known_hosts`. Une clé qui **change** reste refusée, sans nouvelle question.

## 2026-10-13 · Certificats non reconnus : relevés, vérifiés par l'utilisateur, puis épinglés

**Décision.** Un certificat que macOS refuse n'est plus une impasse. FTPS : [`CertificateReader`](../Sources/Fil/Transfer/Trust/CertificateReader.swift) relève le certificat avec `URLSessionStreamTask.startSecureConnection()`, qui passe la connexion FTP en TLS sur place sans rien envoyer d'autre que `AUTH TLS`. WebDAV : le défi de confiance d'`URLSession` fournit le certificat. L'utilisateur voit nom, origine (auto-signé ou non), expiration et empreinte SHA-256 ; s'il accepte, le certificat est épinglé pour **cette connexion** ([`RemoteConnection.trustedCertificate`](../Sources/Fil/Model/Remote.swift), PEM dans `Application Support/Fil/certificates`). Fil ne se connecte alors qu'à ce certificat : FTPS le donne à libcurl comme unique autorité (`CURLOPT_CAINFO`, nom non vérifié), WebDAV compare son empreinte dans le défi. Un certificat différent est refusé avec « le certificat a changé » ([`ProviderError.certificateChanged`](../Sources/Fil/Transfer/RemoteFileProvider.swift)), sans nouvelle question.

**Pourquoi.** Un NAS ou un serveur personnel n'aura jamais de certificat reconnu par macOS ; refuser sans issue poussait à renoncer au chiffrement. Épingler un certificat vérifié à l'œil est plus sûr que « ne rien vérifier » et plus honnête que « tout accepter ». Le serveur FTPS de l'utilisateur change de certificat ? Le refus est volontaire : « Oublier » (réglages de la connexion) redemande la vérification.

**Garde-fous.** Changer l'adresse, le port ou le protocole d'une connexion oublie son certificat : la confiance ne suit pas un autre serveur. Le fichier PEM n'est supprimé que si plus aucune connexion ne l'utilise. Aucune case « faire confiance quand même » sans empreinte affichée.

## 2026-10-13 · Piège Swift : `\r\n` n'est pas `\n`

**Décision.** La fin d'une réponse FTP se détecte sur les octets ([`CertificateReader.isCompleteReply`](../Sources/Fil/Transfer/Trust/CertificateReader.swift)), pas avec `hasSuffix("\n")`.

**Pourquoi.** Pour Swift, `\r\n` est un seul caractère : `"a\r\n".hasSuffix("\n")` est faux. La lecture attendait une fin qui ne venait pas et abandonnait au bout de dix secondes. Trouvé par le test d'intégration FTPS ; couvert par un test de non-régression.

## 2026-10-13 · Modification sur place

**Décision.** « Modifier » (menu contextuel, ⌘E) télécharge le fichier dans `~/Library/Caches/Fil/Edits`, l'ouvre dans l'éditeur, surveille la copie et renvoie chaque enregistrement ([`EditCoordinator`](../Sources/Fil/App/EditCoordinator.swift)). Un enregistrement se reconnaît à une date ou une taille qui change, **vue deux fois de suite** (l'éditeur n'est pas envoyé à mi-écriture), puis à un contenu qui change vraiment (condensé SHA-256) : un fichier simplement « touché » n'envoie rien. Chaque envoi passe par le chemin atomique des transferts ([`TransferRunner.replaceFile`](../Sources/Fil/Transfer/TransferRunner.swift)) sous le nom exact du serveur, sans le renormaliser.

**Conflits.** Avant d'envoyer, Fil relit taille et date du fichier distant : si elles ne sont plus celles du téléchargement (ou si le fichier a disparu), rien n'est envoyé. L'utilisateur choisit « Écraser » ou « Abandonner ». La date posée par notre propre envoi devient la nouvelle référence : elle n'est pas un conflit.

**Pertes évitées.** La copie locale n'est jamais supprimée tant qu'elle porte des changements non envoyés : « Terminer » envoie d'abord un dernier enregistrement et garde la copie en cas de conflit ou d'échec ; quitter Fil avec des changements en attente demande confirmation et laisse les copies une semaine. Un échec n'est pas rejoué en boucle : un nouvel enregistrement, ou « Réessayer », relance. Un fichier déjà ouvert se rouvre au lieu de se dupliquer, parce que deux copies se disputeraient le même fichier. Limite : 64 Mo.

**Éditeur.** Réglable (Réglages › Modification). Sans choix, l'application que macOS associe au fichier, sauf si c'est un navigateur (un `.html` s'y afficherait au lieu de s'y modifier) : on prend alors l'éditeur de texte par défaut ([`EditorLauncher`](../Sources/Fil/App/EditorLauncher.swift)).

## 2026-10-16 · Numéro de version : une seule source, dans le code

**Décision.** La version vit dans [`AppVersion.current`](../Sources/Fil/Model/AppVersion.swift) (aujourd'hui `0.1.2`, format `majeure.mineure.correctif`). `Tools/bundle.sh` la recopie dans `CFBundleShortVersionString` du paquet et pose `CFBundleVersion` au nombre de commits. `Support/Info.plist` la répète ; un test ([`AppVersionTests`](../Tests/FilTests/AppVersionTests.swift)) échoue s'il ne la suit plus. La version s'affiche dans « À propos de Fil » et en pied des réglages.

**Pourquoi.** `swift run Fil` n'a pas d'`Info.plist` : lire la version dans le paquet aurait donné une fenêtre « À propos » vide en développement. Une constante Swift marche dans les deux cas, et un seul endroit à changer évite qu'un testeur rapporte un bug contre un numéro faux.

**Monter de version.** Changer `AppVersion.current` et `Support/Info.plist`, puis `swift test`.

## 2026-10-16 · Favoris : des connexions épinglées

**Décision.** Une connexion porte [`RemoteConnection.isFavorite`](../Sources/Fil/Model/Remote.swift). Les favoris forment la première section de la barre latérale, dans l'ordre de la liste ; les neuf premiers s'ouvrent avec ⌘1 à ⌘9 ([`AppModel.openFavorite`](../Sources/Fil/App/AppModel.swift)). Un favori à qui il manque un réglage s'affiche au lieu de se connecter. Le champ est absent des anciens favoris : il vaut `false` au décodage, sans changer `ConnectionStore.currentVersion`.

**Pourquoi.** Toutes les connexions sont déjà enregistrées ; ce qui manquait, c'est de distinguer les deux ou trois serveurs de tous les jours des autres, et d'y aller sans souris.

## 2026-10-16 · Renommer : le nom est vérifié avant, jamais écrasé

**Décision.** « Renommer… » (menu contextuel, ⇧⌘R) passe par `move` ([`BrowserModel.rename`](../Sources/Fil/App/BrowserModel.swift)). Comme `move` remplace sa destination, Fil refuse d'abord un nom déjà présent dans le dossier affiché, un nom vide, un `/`, et un fichier (ou un dossier qui en contient un) ouvert dans l'éditeur. Entrée garde son rôle : ouvrir ou télécharger.

**Pourquoi.** Dans le Finder, Entrée renomme ; dans Fil, à 3 h du matin, Entrée doit lancer le transfert. Un renommage ne doit jamais faire disparaître un voisin.

## 2026-10-16 · Glisser vers le Finder : une promesse tenue par la file des transferts

**Décision.** Chaque ligne du tableau fournit un `NSItemProvider` ([`BrowserModel.dragItem`](../Sources/Fil/App/DragOut.swift)) qui promet un fichier (ou un dossier) sans rien télécharger. Au dépôt, le téléchargement passe par [`TransferQueue.download(_:via:into:promise:)`](../Sources/Fil/Transfer/TransferQueue.swift) vers `~/Library/Caches/Fil/Drags/<uuid>`, puis le fichier est remis au destinataire, qui en fait sa copie. Annuler dans le plateau répond au Finder ; annuler dans le Finder annule le transfert. Un transfert promis ne se relance pas : personne ne l'attendrait plus. Les dossiers de dépôt de plus d'un jour sont effacés au lancement ; un fichier venant de ce cache et redéposé sur Fil n'est pas renvoyé au serveur.

**Pourquoi.** `TableRow.itemProvider` garde le tableau SwiftUI et la sélection multiple, là où `NSFilePromiseProvider` demandait de repasser à `NSTableView`. Passer par la file donne gratuitement la progression, l'annulation et l'écriture atomique.


## 2026-10-16 · Icône : une bobine de fil, dans la famille de Cairn

**Décision.** L'icône est une bobine dont les deux joues sont des galets à l'encre (`#1C2636`) et dont le fil enroulé, puis le bout libre qui file vers la droite, portent la seule couleur, l'accent bleu (`#3866B3`). Le fond reprend le ciel dégradé et la colline de l'icône de Cairn, dans la palette de Fil ([`Palette`](../Sources/Fil/Design/Palette.swift)). Les sources sont dans `Support/Icon/` : `Fil.svg` (icône), `fil-mark.svg` (marque seule), `Fil-1024.png` et `Fil.icns`. `Tools/bundle.sh` copie `Fil.icns` dans le paquet ; `CFBundleIconFile` le désigne dans `Support/Info.plist`.

**Pourquoi.** Un cairn n'a pas de sens pour un client de transferts. Une bobine, c'est le nom de l'app ; ses joues en galets la rendent parente de Cairn sans la copier. Formes plates, une seule couleur d'accent : lisible à 16 px.

**Changer l'icône.** Modifier `Fil.svg`, puis regénérer : `qlmanage -t -s 1024` pour le PNG, `sips` vers un `.iconset`, puis `iconutil -c icns`.

## 2026-10-16 · Ouvrir dans le Finder : NetFS, pour WebDAV et kDrive seulement

**Décision.** Une connexion WebDAV ou kDrive ouverte peut être montée comme volume (« Ouvrir dans le Finder », ⇧⌘O, bouton discret de la barre d'outils). [`NetFSVolumes`](../Sources/Fil/Transfer/FinderVolumes.swift) appelle `NetFSMountURLAsync` sans fenêtre système, avec l'identifiant et le mot de passe de la session (jamais dans l'URL), reprend un volume déjà monté depuis la même adresse, puis ouvre le dossier affiché dans Fil. [`FinderMount.target(for:)`](../Sources/Fil/Transfer/FinderVolumes.swift) refuse, avec une raison, un serveur dont le certificat n'est approuvé que dans Fil : le Finder ne connaît pas cette approbation. Le monteur est derrière le protocole `FinderVolumes`, simulé dans les tests ; un test d'intégration monte le vrai WebDAV local.

**Pourquoi.** macOS monte WebDAV en écriture sans extension ni signature, mais FTP en lecture seule et ni FTPS ni SFTP. Proposer un volume FTP en lecture seule sèmerait la confusion. L'exploration complète est dans [`docs/FINDER.md`](FINDER.md) ; FTP, FTPS et SFTP attendent un File Provider.

**Limites connues.** Le Finder écrit des `._*` et `.DS_Store` sur le serveur (dit dans l'aide du bouton). Une fois monté, le volume vit sans Fil : fermer la connexion ne le démonte pas, et un serveur qui tombe gèle le Finder, pas Fil.

## 2026-10-16 · Transferts : le Mac reste éveillé, la fin est notifiée, un blocage est dit

**Décision.** La file des transferts prévient un [`TransferActivity`](../Sources/Fil/Transfer/TransferQueue.swift) quand elle passe du repos au travail et inversement. L'implémentation système, [`SystemTransferActivity`](../Sources/Fil/App/SystemTransferActivity.swift), ouvre une activité `ProcessInfo.beginActivity(.userInitiated)` (pas de veille d'inactivité ni d'App Nap, l'écran peut s'éteindre, refermer un portable l'endort quand même) et la referme quand la file se vide. À ce moment, si Fil n'est pas au premier plan, une notification avec son dit le résultat du lot, écrit par [`TransferBatchOutcome`](../Sources/Fil/Model/TransferBatch.swift) : le nom du fichier s'il est seul, le nombre et la taille sinon, la raison s'il y a un seul échec. Rien n'est dit si tout a été annulé à la main ; un glisser vers le Finder ne compte pas. L'autorisation des notifications est demandée au premier transfert, et seulement depuis un paquet `.app` (`swift run` n'en a pas). Enfin, un transfert en cours sans aucun progrès depuis [`TransferItem.stallDelay`](../Sources/Fil/Model/TransferItem.swift) (20 s) le dit dans sa phrase, à la place d'un débit moyen et d'un temps restant qui mentiraient, et le résumé du plateau compte ceux qui n'avancent plus.

**Pourquoi.** Repris de Rushes : à 3 h du matin, on lance un envoi et on part ailleurs. Un Mac qui s'endort coupe la connexion, un transfert silencieux laisse douter. Devant Fil, le plateau suffit : la notification est pour celui qui a changé de fenêtre.

## 2026-10-18 · Fil pour iPhone et iPad : même modèle, WebDAV et kDrive d'abord

**Décision.** Une application iOS 17 vit dans `iOS/`. Son projet Xcode ([`iOS/Fil.xcodeproj`](../iOS/Fil.xcodeproj/project.pbxproj)) n'a pas de copie du code partagé : il compile directement, par dossiers synchronisés (Xcode 16), `Sources/Fil/Model`, `Design`, `Transfer` et `App`, moins une liste d'exclusions (libcurl, SFTP, NetFS, modification sur place, glisser vers le Finder, point d'entrée et effets système du Mac). Les pages iOS sont dans `iOS/Fil/Views/`, une par phase comme sur Mac, avec [`AppModel`](../Sources/Fil/App/AppModel.swift) et [`BrowserModel`](../Sources/Fil/App/BrowserModel.swift) inchangés pour l'essentiel ; leurs dépendances propres au Mac sont derrière `#if os(macOS)`. Sur iOS, [`RemoteProtocol.unavailableReason`](../Sources/Fil/Model/Remote.swift) bloque FTP, FTPS et SFTP avec une phrase lisible, et une nouvelle connexion part en WebDAV ([`RemoteProtocol.preferred`](../Sources/Fil/Model/Remote.swift)). Les téléchargements vont dans `Documents`, visible dans l'app Fichiers sous « Sur mon iPhone › Fil » ; les fichiers à envoyer sont d'abord recopiés hors de l'accès accordé par le sélecteur ([`UploadStaging`](../iOS/Fil/UploadStaging.swift)). Les photos et vidéos passent par `PhotosPicker`, au format d'origine (`preferredItemEncoding: .current`, sans conversion en JPEG), recopiées de la même façon ([`StagedMedia`](../iOS/Fil/UploadStaging.swift)) ; aucun accès à la photothèque n'est demandé. Les mots qui désignent l'appareil passent par [`Platform`](../Sources/Fil/Model/Platform.swift) (« ce Mac » / « cet appareil »), la typographie iOS suit les styles de texte du système ([`TypeScale`](../Sources/Fil/Design/TypeScale.swift)). [`IOSProjectTests`](../Tests/FilTests/IOSProjectTests.swift) vérifie depuis `swift test` que la version suit `AppVersion`, que chaque exclusion désigne un vrai fichier et qu'aucun fichier partagé n'importe AppKit, NetFS ou CCurl sans garde.

**Pourquoi.** WebDAV ne demande qu'URLSession et Security, présents sur iOS : c'est le chemin le plus court vers un Fil de poche, kDrive compris. FTP passe par la libcurl de macOS et SFTP par `/usr/bin/ssh`, qui n'existent pas sur iOS ; les porter demande une bibliothèque embarquée (libcurl compilée, ou une pile SSH), donc une décision de dépendance à part. Un paquet SwiftPM ne sait pas produire une application iOS : le projet Xcode est le minimum, et les dossiers synchronisés évitent d'y tenir une liste de fichiers. Rendre une bibliothèque `FilCore` publique aurait touché chaque déclaration du Mac pour le même résultat.

**Limites connues.** Pas de date d'expiration sur la page de certificat (`SecCertificateCopyValues` n'existe pas sur iOS). Les favoris ne passent pas du Mac à l'iPhone.

**Construire.** Ouvrir `iOS/Fil.xcodeproj` dans Xcode 16 ou plus récent, choisir une équipe dans « Signing & Capabilities », lancer. L'identifiant était `com.fil.app` ; il est `eu.stevenrsl.fil` depuis le 2026-12-01 (voir plus haut).

## 2026-10-18 · iOS : les fichiers WebDAV continuent en arrière-plan

**Décision.** Sur iOS, chaque [`WebDAVProvider`](../Sources/Fil/Transfer/WebDAV/WebDAVProvider.swift) ouvre une seconde session, d'arrière-plan ([`BackgroundTransferSession`](../Sources/Fil/Transfer/WebDAV/WebDAVProvider.swift), un identifiant par fournisseur), réservée aux GET et PUT de fichiers ; PROPFIND, HEAD, MOVE, MKCOL et DELETE restent sur la session éphémère. Le reste du chemin ne change pas : mêmes délégué, reprise par `Range`, envoi sous `.filpart` puis renommage. Fil suspendu, iOS mène le fichier en cours, puis réveille Fil ([`FilAppDelegate`](../iOS/Fil/BackgroundSessions.swift)) : la tâche Swift qui attendait reprend, la file renomme l'envoi ou enchaîne le fichier suivant dans le sursis qu'ouvre [`MobileTransferActivity`](../iOS/Fil/MobileTransferActivity.swift), et la notification de fin part. [`BackgroundSessions`](../iOS/Fil/BackgroundSessions.swift) garde le gestionnaire qu'iOS confie à chaque réveil et le rappelle quand la session a tout livré. Le fournisseur reste injecté par `AppModel(makeProvider:)` ([`MobileProviders`](../iOS/Fil/BackgroundSessions.swift)) : macOS n'a aucune session d'arrière-plan. L'écran n'est plus tenu allumé.

**Pourquoi.** À 3 h du matin, on lance l'envoi et on pose le téléphone. Une session d'arrière-plan est la seule façon, sur iOS, qu'un transfert survive au verrouillage, et WebDAV utilisait déjà des tâches sur fichier : le changement tient dans le fournisseur. Les requêtes courtes ne peuvent pas passer par elle, et n'en ont pas besoin.

**Sécurité.** iOS enregistre les requêtes d'une session d'arrière-plan pour les mener sans Fil : aucun mot de passe n'y figure. L'identifiant passe par la réponse au défi d'authentification, en mémoire (`.forSession`) ; la session n'a ni cache, ni cookies, ni stockage d'identifiants. Un certificat épinglé est vérifié par le même délégué.

**Fil tué entre-temps** (mémoire, ou fermeture depuis le sélecteur d'apps). La file vivait en mémoire : personne n'attend plus ces fichiers. Les identifiants des sessions ouvertes sont notés dans les préférences (`fil.backgroundSessions`, rien de secret) ; au lancement suivant, ou au réveil qu'iOS provoque pour elles, ces sessions sont rouvertes, leurs tâches annulées, puis fermées. Un envoi interrompu laisse son `.filpart` sur le serveur, comme sur Mac.

## 2026-10-18 · iOS : aperçu des photos

**Décision.** Sur iOS, toucher une photo (extension dont l'`UTType` est une image : JPEG, HEIC, PNG, RAW…) l'ouvre en plein écran ([`PhotoPreviewPage`](../iOS/Fil/Views/PhotoPreviewPage.swift)) au lieu de la télécharger ; on balaie vers les autres photos du dossier, dans l'ordre affiché. Les autres fichiers gardent le geste d'avant. [`PhotoPreviewModel`](../iOS/Fil/PhotoPreviewModel.swift) télécharge le fichier entier par le fournisseur dans `Caches/Aperçus`, le réduit par ImageIO à 2 800 px de côté (orientation EXIF appliquée, aperçu intégré pour les RAW) et ne garde en mémoire que la photo affichée et ses voisines ; la suivante se charge dès que l'affichée est prête, une à la fois. « Enregistrer dans Fichiers » (le seul bouton plein) copie le fichier du cache dans `Documents` sans retélécharger, et le partage d'iOS envoie le fichier d'origine vers Photos, Messages ou AirDrop. Fond noir dans les deux apparences ([`Palette.darkroom`](../Sources/Fil/Design/Palette.swift)).

**Pourquoi.** Un dossier de photos (1 703 JPEG de 20 à 28 Mo dans le premier essai réel) se parcourt pour choisir, pas pour tout télécharger. WebDAV ne fournit pas de vignettes : le fichier entier est le seul chemin sans API propre au serveur. Une photo par une, avec la suivante préparée, garde le geste fluide sans saturer le lien.

**Cache.** Une entrée par version du fichier (chemin, taille, date du listing) : un fichier changé sur le serveur ne ressort jamais du cache. Le dossier est effacé à chaque lancement, et iOS peut le vider quand il veut.

## 2026-11-21 · Liste des fichiers en `NSTableView` : le glisser vers le Finder est une vraie promesse

**Décision.** Le tableau de la phase « fichiers » est un `NSTableView` ([`FileTable`](../Sources/Fil/Views/FileTable.swift)) au lieu du `Table` de SwiftUI ; les cellules restent des vues SwiftUI (`FileCell`) pour garder les jetons de `Design/`. Chaque ligne glissée est un `NSFilePromiseProvider` : le Finder ne demande le fichier qu'au dépôt, et [`BrowserModel.deliverPromise`](../Sources/Fil/App/DragOut.swift) le télécharge par la file des transferts directement dans le dossier d'arrivée (« nom (2) » si le nom est pris), sans copie dans le cache. Le tri, la sélection, le double-clic, Entrée, Suppr, le menu contextuel et la recherche par frappe suivent le modèle comme avant. Le tableau reçoit lui-même les dépôts du Finder et refuse ses propres lignes. Remplace la décision du 2026-10-16 sur le chemin du glisser ; [`DragCache`](../Sources/Fil/App/DragOut.swift) ne sert plus qu'à effacer les anciennes copies.

**Pourquoi.** Sur macOS, `TableRow.itemProvider` comme `.draggable` chargent le fichier de façon synchrone au début du glisser, sur le fil principal (`NSItemProvider.loadURLSynchronously`, vu dans un rapport de blocage) : le téléchargement attendait ce même fil, et Fil gelait sans fin. Seule la promesse d'AppKit attend le dépôt sans rien bloquer.


## 2026-11-28 · Une coupure sur un fichier est reprise par Fil avant de faire échouer le transfert

**Décision.** Quand un fichier d'un transfert est coupé (délai dépassé, connexion perdue, fichier incomplet), [`TransferRunner`](../Sources/Fil/Transfer/TransferRunner.swift) attend puis le reprend depuis son partiel, jusqu'à quatre fois (5 s, 15 s, 30 s, 60 s : `TransferRunner.standardRetries`), au lieu de faire échouer tout le transfert. Les autres fichiers du dossier continuent pendant ce temps. Un refus du serveur (droits, authentification, espace) n'est jamais réessayé ; une limite de connexions reste réglée en retirant un ouvrier. Pendant l'attente, la ligne dit « connexion coupée, Fil reprend dans un instant » ([`TransferItem.reconnecting`](../Sources/Fil/Model/TransferItem.swift)). Les délais passent par [`TransferQueue(retryDelays:)`](../Sources/Fil/Transfer/TransferQueue.swift) ; les tests du chemin manuel « Réessayer » les mettent à vide.

**Pourquoi.** Le 2026-11-27, un dossier kDrive (WebDAV) a échoué après 1 329 fichiers : une seule requête restée muette 30 s (`timeoutIntervalForRequest`) arrêtait tout, et il fallait être devant l'écran pour cliquer « Réessayer ». À 3 h du matin, on lance et on part.
