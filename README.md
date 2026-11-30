# linux-sys-net-diag

Script Bash de **diagnostic système et réseau** pour machine Linux. En une seule commande, il collecte les informations essentielles d'un poste ou d'un serveur, teste la connectivité réseau et conserve un rapport horodaté.

Projet réalisé dans le cadre de mon apprentissage en informatique et réseaux (L1 Math-Info, candidature BTS CIEL option Informatique & Réseaux).

---

## Objectif

Quand un poste « ne marche plus », on se pose toujours les mêmes questions : la machine manque-t-elle de ressources ? Le disque est-il plein ? Le réseau local fonctionne-t-il ? Internet est-il accessible ? Le DNS répond-il ? Quels services écoutent sur le réseau ?

`diag.sh` automatise cette première phase de diagnostic et en garde une trace dans un fichier de log, pour comparer l'état d'une machine dans le temps ou joindre le rapport à un ticket de support.

## Fonctionnalités

| # | Section | Ce qui est vérifié |
|---|---------|--------------------|
| 1 | Informations système | Nom de la machine, distribution, noyau, architecture, uptime |
| 2 | CPU | Modèle, nombre de cœurs, charge moyenne, taux d'utilisation mesuré sur 1 s |
| 3 | RAM | Mémoire utilisée / disponible, swap |
| 4 | Disques | Occupation de chaque partition, **alerte rouge au-delà de 80 %** |
| 5 | Réseau | Interfaces, adresse IP locale, passerelle, serveurs DNS |
| 6 | Connectivité | Ping de la passerelle, ping de `8.8.8.8`, résolution DNS de `google.com`, avec une petite analyse de l'origine de la panne |
| 7 | Ports TCP | Liste des ports en écoute (avec le nom du processus si lancé en root) |
| – | Log | Rapport enregistré dans `logs/diag_AAAA-MM-JJ_HH-MM-SS.log` |

## Prérequis

- Un système **Linux** (testé sur Debian/Ubuntu) avec **Bash 4 ou plus récent**
- Les commandes suivantes, présentes par défaut sur la plupart des distributions :

| Commande | Paquet Debian/Ubuntu | Rôle dans le script |
|----------|----------------------|---------------------|
| `ip`, `ss` | `iproute2` | Interfaces, routes, ports en écoute |
| `ping` | `iputils-ping` | Tests de connectivité |
| `free` | `procps` | Mémoire RAM et swap |
| `df`, `timeout` | `coreutils` | Espace disque, délai maximum pour le DNS |
| `getent` | `libc-bin` | Résolution DNS |

Si une commande manque, le script le signale au démarrage et indique quoi installer :

```bash
sudo apt install iproute2 iputils-ping procps
```

> Le script ne fonctionne pas sous macOS ni sous Windows natif (commandes `ip` et `ss` absentes). Sous Windows, il peut être lancé dans WSL.

## Installation et lancement

```bash
# 1. Récupérer le projet
git clone https://github.com/<ton-pseudo>/linux-sys-net-diag.git
cd linux-sys-net-diag

# 2. Rendre le script exécutable (à faire une seule fois)
chmod +x diag.sh

# 3. Lancer le diagnostic
./diag.sh
```

Pour afficher aussi le **nom des processus** qui écoutent sur chaque port, lancer avec les droits administrateur :

```bash
sudo ./diag.sh
```

Pour afficher l'aide : `./diag.sh -h`

### Code de sortie

| Code | Signification |
|------|---------------|
| `0` | Aucun problème détecté |
| `1` | Au moins une alerte (disque > 80 %, ping en échec, DNS en échec…) |
| `2` | Erreur d'exécution (commande manquante, dossier `logs/` impossible à créer) |

Ce code permet d'utiliser le script dans une automatisation, par exemple avec `cron` :

```bash
# Diagnostic tous les jours à 8h00
0 8 * * * /chemin/vers/linux-sys-net-diag/diag.sh > /dev/null
```

## Aperçu de la sortie

Extrait d'une exécution (le rapport complet est dans [`exemple_rapport.txt`](exemple_rapport.txt)). Dans un terminal, les jauges et les statuts s'affichent en couleur : vert pour la normale, rouge pour une alerte.

```text
============================================================
   DIAGNOSTIC SYSTÈME ET RÉSEAU - linux-sys-net-diag
============================================================
  Date                 : 30/11/2026 14:32:05
  Utilisateur          : root

1. INFORMATIONS SYSTÈME
------------------------------------------------------------
  Nom de la machine    : pc-bts-ciel
  Système (OS)         : Ubuntu 22.04.5 LTS
  Noyau (kernel)       : 5.15.0-125-generic
  Uptime               : 2 j 4 h 17 min

4. ESPACE DISQUE (alerte au-delà de 80 %)
------------------------------------------------------------
  /                  [########------------]  44%  (41G utilisés sur 98G, 52G libres)
  /home              [##################--]  90%  (188G utilisés sur 220G, 21G libres)
  [ALERTE]  /home à 90 % (seuil d'alerte : 80 %)

6. TESTS DE CONNECTIVITÉ
------------------------------------------------------------
  [OK]      Passerelle par défaut (192.168.1.1) : joignable, latence moyenne 2.847 ms
  [OK]      Internet (DNS Google) (8.8.8.8) : joignable, latence moyenne 14.392 ms
  [OK]      Résolution DNS de google.com : 142.250.179.110

  [INFO]    Connectivité complète : réseau local, Internet et DNS fonctionnent.

7. PORTS TCP EN ÉCOUTE
------------------------------------------------------------
  PORT     ADRESSE                    PROCESSUS
  22       0.0.0.0                    sshd
  80       0.0.0.0                    nginx
  3306     127.0.0.1                  mysqld

RÉSUMÉ
------------------------------------------------------------
  1 problème(s) détecté(s) : voir les lignes [ALERTE] ci-dessus.
```

## Structure du projet

```text
linux-sys-net-diag/
├── diag.sh              # Le script de diagnostic
├── exemple_rapport.txt  # Exemple de rapport généré
├── README.md            # Cette documentation
├── .gitignore           # Évite de publier les logs personnels
└── logs/                # Créé automatiquement au premier lancement
    └── diag_2026-11-30_14-32-05.log
```

## Fonctionnement du script

Le script est découpé en **petites fonctions** ayant chacune un rôle précis, appelées dans l'ordre par `lancer_diagnostic` :

```text
main
 ├── verifier_prerequis      → vérifie que ip, ss, ping... sont installés
 └── lancer_diagnostic       → enchaîne les sections, résultat envoyé à l'écran ET au log (tee)
      ├── diag_systeme       → hostname, OS, noyau, uptime
      ├── diag_cpu           → lecture de /proc/stat à 1 s d'intervalle
      ├── diag_ram           → free -m
      ├── diag_disque        → df -hP
      ├── diag_reseau        → ip -br addr, ip route
      ├── diag_connectivite  → tester_ping (x2) + tester_dns
      └── diag_ports         → ss -tlnp
```

Principales commandes utilisées :

| Besoin | Commande / fichier | Explication |
|--------|--------------------|-------------|
| Taux d'utilisation du CPU | `/proc/stat` | Compteurs cumulés depuis le démarrage : on les lit deux fois à 1 s d'écart et on calcule la différence |
| RAM réellement disponible | `free -m` (colonne *available*) | Plus fiable que la colonne *free*, qui ignore le cache réutilisable |
| Occupation des disques | `df -hP` | `-h` : tailles lisibles, `-P` : une ligne par partition |
| Adresse IP locale | `ip route get 8.8.8.8` | Indique l'IP source utilisée pour sortir vers Internet |
| Passerelle par défaut | `ip route show default` | Adresse du routeur (la « box ») |
| Test de connectivité | `ping -c 3 -W 2` | 3 paquets, 2 s d'attente maximum par réponse |
| Résolution DNS | `getent ahostsv4` | Utilise la même configuration DNS que les applications du système |
| Ports en écoute | `ss -tlnp` | `t` TCP, `l` listening, `n` numérique, `p` processus |
| Log + affichage | `tee` | Duplique la sortie : écran et fichier |

### Choix de conception

- **Pas de `set -e`** : un test réseau qui échoue ne doit pas arrêter le diagnostic, c'est justement l'information recherchée. `set -u` est activé pour détecter les variables mal orthographiées.
- **Logique d'interprétation** : selon que la passerelle, Internet et le DNS répondent ou non, le script suggère où chercher la panne (câble/Wi-Fi, box/opérateur, ou DNS).
- **Log propre** : les couleurs ne sont activées que dans un terminal, et les codes couleur sont retirés du fichier de log.
- **Sorties prévisibles** : le script force `LC_ALL=C.UTF-8` pour que le format des commandes ne dépende pas de la langue du système.

## Pistes d'amélioration

- Choisir le seuil d'alerte et les cibles de ping en argument (`--seuil 90`, `--cible 1.1.1.1`)
- Alerter sur les ports sensibles ouverts (Telnet 23, FTP 21…)
- Envoyer le rapport par e-mail lorsque le code de sortie vaut `1`
- Supprimer automatiquement les logs de plus de 30 jours
- Ajouter la surveillance des services (`systemctl is-active ssh`)

## Licence

Projet pédagogique, libre d'utilisation et de modification.
