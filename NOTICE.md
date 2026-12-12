# GHSTX 0.5.2 — iPhone

Dépose les fichiers extraits à la racine du dépôt puis lance ghstx-ios dans Codemagic. Le fichier à signer est GHSTX-0.5.2-unsigned.ipa. La version iPhone utilise iOS 17.4 au minimum. Le simulateur teste l'interface seule. Le moteur natif s'ajoute pendant la compilation iPhone.

## Données mobiles expérimentales
Après le jumelage, connecte WireGuard et laisse les composants de développement se télécharger. Maintiens un point, puis choisis Données mobiles dans le menu.
* Essai direct conserve les données mobiles et tente une seule connexion pour le point. Le DDI doit déjà être monté. La connexion de jumelage reste nécessaire.
* Pause des données garde le mode avion désactivé. Coupe les données cellulaires dans le centre de contrôle, reviens dans GHSTX et confirme. Dès que le point est accepté, réactive les données. Le contrôle attend trois secondes de disponibilité du réseau mobile avant de redemander le point.
* Préparer le DDI et appliquer conserve le parcours classique.
* Le mode avion interrompt les appels et les données.
Ces modes sont expérimentaux. En cas d’échec, rétablis tes données et vérifie la position dans Plans. Le code 3 désigne un échec du tunnel et ne démontre pas à lui seul la cause. Pour revenir au GPS réel, utilise GPS réel avant de couper le tunnel, puis vérifie la position dans Plans. Si nécessaire, redémarre et vérifie à nouveau. La pause des données s’inspire d’un essai de renouvellement d’apps dans SideStore, https://github.com/SideStore/SideStore/issues/1505 . Aucune validation GPS sur iOS 27.2.1.
Méthode inspirée de la documentation publique de https://github.com/raph559/WaypointApp . Son essai sur iOS 26 avec LocalDevVPN ne valide pas cette implémentation WireGuard sur iOS 27. Le mode mobile est absent du simulateur.

## Connexion
Installe WireGuard depuis https://apps.apple.com/ca/app/wireguard/id1441195209 sur le même iPhone. Importe GHSTX.conf dans WireGuard avec + et active ce tunnel. Le profil utilise les paramètres publics de SideStore/em_proxy v0.9.3, sans son DNS. Il ne convient pas pour protéger ta navigation. Le point de terminaison est local, et la route vise 10.7.0.0/24. Désactive le tunnel après usage. Un autre service qui écoute sur le même port local peut empêcher la connexion. Si besoin, ferme les autres apps de jumelage et relance GHSTX. Ouvre le menu de GHSTX puis Connexion GPS. Utilise un jumelage valide pour cet iPhone et les autorisations de développement demandées. N'envoie jamais de fichier de jumelage à une autre personne. Garde ce fichier hors du dépôt et de Codemagic. Si nécessaire, consulte les instructions du projet amont sur https://github.com/truongkma/t-location#requirements .

L'écran de connexion et les réglages du moteur peuvent afficher les noms TLocation ou LocalDevVPN. Ils font partie du même exécutable. Le moteur et le profil VPN sont distincts. Aucun profil réseau n'est installé par cette archive. Les commandes de position ne passent plus par un lien d'application.

## Carte
Maintiens un point puis touche Appliquer pour demander ce point fixe au moteur. Contrôle ensuite dans Plans. GPS réel demande l'arrêt. Ma position recentre sur la mesure iOS, qui peut être simulée. Cadrer le trajet reste séparé. La flèche annule le repère en attente ou retire le dernier point. Dans Modifier les étapes, balaie une ligne pour la supprimer. Rétablir l'étape annule la dernière suppression avant une autre modification du trajet.

Le joystick et la lecture préparent des points dans la carte. Ils ne diffusent pas une trajectoire GPS aux autres apps. Un arrêt du VPN, une suspension ou un redémarrage peut interrompre la simulation. Ne compte pas sur une simulation pour la navigation ou la sécurité. Vérifie le retour au GPS réel après usage.

## Origine
GHSTX, modifications du 11 décembre 2026. Code intégré sous GNU AGPL v3, voir LICENSE.
Projet d'origine https://github.com/truongkma/t-location/tree/23e2fdd1c8785b81b1e01119114907200bafd4a9 par truongkma, dérivé de StikDebug par Stephen Bove et les contributeurs. TLocation contient notamment la bibliothèque idevice de jkcoxson et des bibliothèques natives précompilées. Ces binaires ne sont pas audités ici. La procédure vérifie les fichiers téléchargés, applique les modifications et produit une copie du projet modifié pour consultation. Préserve les licences et le code source correspondant en cas de redistribution.


Le composant WireGuard local provient de https://github.com/SideStore/em_proxy/releases/tag/v0.9.3 sous licence AGPL. Le profil reprend keys/emp.conf de cette version, sans directive DNS. Le fonctionnement sur iOS 27.2.1 et la durée en arrière-plan ne sont pas vérifiés.
