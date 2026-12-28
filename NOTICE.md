# GHSTX 0.5.4 — iPhone

Dépose les fichiers extraits à la racine du dépôt puis lance ghstx-ios dans Codemagic. Le fichier à signer est GHSTX-0.5.4-unsigned.ipa. La version iPhone utilise iOS 17.4 au minimum. Le simulateur teste l'interface seule. Le moteur natif s'ajoute pendant la compilation iPhone.

## Données mobiles (bêta)
1. Installe Clash Mi depuis https://apps.apple.com/app/clash-mi/id6744321968. Dans GHSTX, Menu > Clash Mi, partage le profil GHSTX-clash.yaml vers Fichiers; importe et sélectionne ce profil dans Clash Mi, puis connecte le VPN. Désactive l’ancien tunnel WireGuard et tout autre VPN.
2. Active le mode développeur et importe le fichier de jumelage de ton propre iPhone dans Connexion GPS. Ne partage jamais ce fichier, même avec Codemagic. Laisse les fichiers DDI finir de se télécharger avec Internet.
3. Coupe le Wi-Fi dans Réglages, garde les données cellulaires actives, sélectionne un point et ouvre Menu > Données mobiles > Démarrer.
4. Suis le guide : coupe temporairement les données (pas le mode avion) et reviens dans GHSTX. L’app attend que les routes Wi-Fi et mobiles soient indisponibles avant d’appliquer le point.
5. Réactive les données quand demandé. GHSTX attend une réponse de la session existante lorsque le réseau mobile revient. Vérifie dans Plans.

Si le tunnel ou la session échoue, rétablis les données, vérifie Clash Mi, jumelage, mode développeur et DDI, puis réessaie. Le profil ne fournit pas de proxy distant, ne cache pas l’adresse IP et ne nécessite pas de mot de passe Apple. Le mode mobile n’est pas disponible dans le simulateur. La compatibilité iOS et l’exécution en arrière-plan restent à valider sur un iPhone physique.

Le profil GHSTX-clash.yaml utilise la route locale 10.7.0.1; conserve l’adresse par défaut du moteur. Le composant WireGuard/em_proxy de 0.5.2 n’est plus lié à l’application. La configuration externe est distincte du moteur. Pour le jumelage, voir https://github.com/truongkma/t-location#requirements .

## Carte
Maintiens un point puis touche Appliquer pour demander ce point fixe au moteur. Contrôle ensuite dans Plans. GPS réel demande l'arrêt. Ma position recentre sur la mesure iOS, qui peut être simulée. Cadrer le trajet reste séparé. La flèche annule le repère en attente ou retire le dernier point. Dans Modifier les étapes, balaie une ligne pour la supprimer. Rétablir l'étape annule la dernière suppression avant une autre modification du trajet.

Le joystick et la lecture préparent des points dans la carte. Ils ne diffusent pas une trajectoire GPS aux autres apps. Un arrêt du VPN, une suspension ou un redémarrage peut interrompre la simulation. Ne compte pas sur une simulation pour la navigation ou la sécurité. Vérifie le retour au GPS réel après usage.

## Origine
GHSTX, modifications du 11 décembre 2026. Code intégré sous GNU AGPL v3, voir LICENSE.
Projet d'origine https://github.com/truongkma/t-location/tree/23e2fdd1c8785b81b1e01119114907200bafd4a9 par truongkma, dérivé de StikDebug par Stephen Bove et les contributeurs. TLocation contient notamment la bibliothèque idevice de jkcoxson et des bibliothèques natives précompilées. Ces binaires ne sont pas audités ici. La procédure vérifie les fichiers téléchargés, applique les modifications et produit une copie du projet modifié pour consultation. Préserve les licences et le code source correspondant en cas de redistribution.


Dans les versions antérieures, le composant WireGuard local provenait de https://github.com/SideStore/em_proxy/releases/tag/v0.9.3 sous licence AGPL. L’ancien profil reprenait keys/emp.conf de cette version, sans directive DNS. Le fonctionnement sur iOS 27.2.1 et la durée en arrière-plan ne sont pas vérifiés.

## Correctif 0.5.4
Les commandes attendent maintenant l'accusé de réception du moteur et ne sont
plus rejetées immédiatement après l'envoi. Les erreurs de jumelage, moteur
occupé, réception et tunnel sont différenciées. Sur données mobiles, passe par
le guide au lieu de Retry dans Connexion GPS. Les journaux du moteur sont
disponibles dans ses réglages; ne transmets ni jumelage ni secrets.
