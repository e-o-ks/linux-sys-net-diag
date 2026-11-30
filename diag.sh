#!/usr/bin/env bash
# =============================================================================
#  diag.sh - Diagnostic système et réseau d'une machine Linux
# -----------------------------------------------------------------------------
#  Ce que fait le script :
#    1. Affiche les informations système (hostname, OS, noyau, uptime)
#    2. Mesure l'utilisation du CPU, de la RAM et des disques (alerte > 80 %)
#    3. Affiche les interfaces réseau et l'adresse IP locale
#    4. Teste la connectivité (passerelle, Internet, DNS)
#    5. Liste les ports TCP en écoute
#    6. Enregistre le tout dans logs/diag_AAAA-MM-JJ_HH-MM-SS.log
#
#  Utilisation :   ./diag.sh        (avec sudo : affiche aussi les processus)
#  Code de sortie : 0 = tout va bien
#                   1 = au moins une alerte détectée
#                   2 = erreur d'exécution (commande manquante, etc.)
# =============================================================================

# "set -u" : le script s'arrête si on utilise une variable qui n'existe pas.
# (Cela évite les fautes de frappe silencieuses sur les noms de variables.)
# On n'utilise PAS "set -e" car on veut que le script continue même si un
# test (ex : un ping) échoue : c'est justement ce qu'on cherche à diagnostiquer.
set -u

# On force la langue/l'encodage des commandes : les sorties (ping, df, free...)
# gardent ainsi toujours le même format, ce qui rend l'analyse avec awk fiable,
# et les accents sont correctement alignés dans les tableaux.
export LC_ALL=C.UTF-8

# -----------------------------------------------------------------------------
# 1. CONFIGURATION
# -----------------------------------------------------------------------------

# Seuil (en %) au-delà duquel on affiche une alerte (CPU, RAM, disques).
readonly SEUIL_ALERTE=80

# Dossier où se trouve le script (pour que logs/ soit toujours à côté de diag.sh,
# peu importe depuis quel dossier on lance la commande).
DOSSIER_SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly DOSSIER_LOGS="${DOSSIER_SCRIPT}/logs"

# Nom du fichier de log horodaté, ex : logs/diag_2026-11-30_14-32-05.log
readonly FICHIER_LOG="${DOSSIER_LOGS}/diag_$(date +%Y-%m-%d_%H-%M-%S).log"

# Compteur global : nombre de problèmes détectés pendant le diagnostic.
NB_PROBLEMES=0

# Commandes nécessaires au bon fonctionnement du script.
readonly COMMANDES_REQUISES=(ip ss ping free df getent timeout awk sed)

# Cibles des tests de connectivité.
readonly IP_INTERNET="8.8.8.8"
readonly DOMAINE_TEST="google.com"

# -----------------------------------------------------------------------------
# 2. COULEURS
# -----------------------------------------------------------------------------
# On n'active les couleurs que si la sortie est un vrai terminal ("-t 1").
# Ainsi, si on redirige vers un fichier, il n'y a pas de caractères parasites.
if [ -t 1 ]; then
    ROUGE=$'\033[1;31m'
    VERT=$'\033[1;32m'
    JAUNE=$'\033[1;33m'
    BLEU=$'\033[1;36m'
    RESET=$'\033[0m'
else
    ROUGE="" ; VERT="" ; JAUNE="" ; BLEU="" ; RESET=""
fi

# Ligne de séparation de 60 tirets (construite une seule fois).
SEPARATEUR="$(printf '%60s' '' | tr ' ' '-')"
readonly SEPARATEUR

# -----------------------------------------------------------------------------
# 3. FONCTIONS D'AFFICHAGE (petites briques réutilisées partout)
# -----------------------------------------------------------------------------

# Affiche un titre de section :  titre "1. INFORMATIONS SYSTÈME"
titre() {
    echo
    echo "${BLEU}$*${RESET}"
    echo "${BLEU}${SEPARATEUR}${RESET}"
}

# Affiche une ligne "libellé : valeur" bien alignée sur 20 caractères.
# (Le padding est calculé à la main avec ${#libelle}, car printf compterait les
# octets et non les caractères : les lettres accentuées casseraient l'alignement.)
ligne() {
    local libelle="$1"
    local valeur="$2"
    local espaces=$(( 20 - ${#libelle} ))
    [ "$espaces" -lt 0 ] && espaces=0
    printf "  %s%*s : %s\n" "$libelle" "$espaces" "" "$valeur"
}

# Messages de statut : [OK], [INFO] et [ALERTE].
ok()   { echo "  ${VERT}[OK]${RESET}      $*"; }
info() { echo "  ${JAUNE}[INFO]${RESET}    $*"; }

# Une alerte augmente le compteur de problèmes (utilisé pour le code de sortie).
alerte() {
    echo "  ${ROUGE}[ALERTE]${RESET}  $*"
    NB_PROBLEMES=$((NB_PROBLEMES + 1))
}

# Affiche une jauge de pourcentage, par exemple :
#   /      [####----------------]  23%  (12G utilisés sur 50G)
# Arguments : $1 = libellé, $2 = pourcentage (entier), $3 = détail à afficher
# Si le pourcentage dépasse le seuil, la jauge passe en rouge et une alerte s'affiche.
afficher_jauge() {
    local libelle="$1"
    local pourcentage="$2"
    local detail="$3"
    local largeur=20                                   # nombre de cases de la jauge
    local rempli=$(( pourcentage * largeur / 100 ))    # cases pleines '#'
    local vide=$(( largeur - rempli ))                 # cases vides '-'
    local couleur="$VERT"

    # Au-delà du seuil, on passe la jauge en rouge.
    if [ "$pourcentage" -gt "$SEUIL_ALERTE" ]; then
        couleur="$ROUGE"
    fi

    # On fabrique les cases avec printf + tr (astuce : on crée N espaces puis
    # on remplace chaque espace par le caractère voulu).
    local cases_pleines cases_vides
    cases_pleines="$(printf '%*s' "$rempli" '' | tr ' ' '#')"
    cases_vides="$(printf '%*s' "$vide" '' | tr ' ' '-')"

    printf "  %-18s %s[%s%s]%s %3d%%  %s\n" \
        "$libelle" "$couleur" "$cases_pleines" "$cases_vides" "$RESET" \
        "$pourcentage" "$detail"

    if [ "$pourcentage" -gt "$SEUIL_ALERTE" ]; then
        alerte "${libelle} à ${pourcentage} % (seuil d'alerte : ${SEUIL_ALERTE} %)"
    fi
}

# -----------------------------------------------------------------------------
# 4. DIAGNOSTIC SYSTÈME
# -----------------------------------------------------------------------------

diag_systeme() {
    titre "1. INFORMATIONS SYSTÈME"

    # Nom de la distribution : on lit /etc/os-release dans un sous-shell "( )"
    # pour ne pas polluer les variables du script.
    local os
    os="$( . /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-inconnu}" )"

    # Uptime : /proc/uptime contient le nombre de secondes depuis le démarrage.
    # On le convertit en jours / heures / minutes (affichage en français).
    local secondes jours heures minutes
    secondes="$(cut -d. -f1 /proc/uptime)"
    jours=$(( secondes / 86400 ))
    heures=$(( (secondes % 86400) / 3600 ))
    minutes=$(( (secondes % 3600) / 60 ))

    ligne "Nom de la machine" "$(hostname)"
    ligne "Système (OS)" "${os:-inconnu}"
    ligne "Noyau (kernel)" "$(uname -r)"
    ligne "Architecture" "$(uname -m)"
    ligne "Uptime" "${jours} j ${heures} h ${minutes} min"
    ligne "Démarrée le" "$(uptime -s 2>/dev/null || echo 'inconnu')"
}

# -----------------------------------------------------------------------------
# 5. DIAGNOSTIC CPU
# -----------------------------------------------------------------------------

# Lit la première ligne de /proc/stat (compteurs CPU cumulés depuis le boot)
# et affiche deux nombres : "temps_total temps_inactif".
lire_cpu() {
    local user nice system idle iowait irq softirq steal
    # "_" sert à ignorer le premier mot ("cpu") et le reste de la ligne.
    read -r _ user nice system idle iowait irq softirq steal _ < /proc/stat
    echo "$(( user + nice + system + idle + iowait + irq + softirq + steal )) $(( idle + iowait ))"
}

diag_cpu() {
    titre "2. UTILISATION DU CPU"

    # Principe : on lit les compteurs deux fois, à 1 seconde d'intervalle.
    # La différence nous donne l'activité réelle du processeur sur cette seconde.
    local total1 inactif1 total2 inactif2
    read -r total1 inactif1 <<< "$(lire_cpu)"
    sleep 1
    read -r total2 inactif2 <<< "$(lire_cpu)"

    local delta_total=$(( total2 - total1 ))
    local delta_inactif=$(( inactif2 - inactif1 ))
    local usage=0
    if [ "$delta_total" -gt 0 ]; then
        # usage (%) = temps actif / temps total
        usage=$(( 100 * (delta_total - delta_inactif) / delta_total ))
    fi

    local modele
    modele="$(grep -m1 'model name' /proc/cpuinfo 2>/dev/null | cut -d: -f2- | sed 's/^ *//')"

    ligne "Processeur" "${modele:-inconnu}"
    ligne "Cœurs logiques" "$(nproc)"
    ligne "Charge moyenne" "$(cut -d' ' -f1-3 /proc/loadavg)  (1 / 5 / 15 min)"
    afficher_jauge "CPU" "$usage" "(mesuré sur 1 seconde)"
}

# -----------------------------------------------------------------------------
# 6. DIAGNOSTIC MÉMOIRE (RAM)
# -----------------------------------------------------------------------------

diag_ram() {
    titre "3. MÉMOIRE RAM"

    # "free -m" affiche la mémoire en Mo. On récupère avec awk :
    #   colonne 2 = total, colonne 7 = disponible (mémoire réellement utilisable).
    local total dispo
    read -r total dispo < <(free -m | awk '/^Mem:/ {print $2, $7}')

    local utilise=$(( total - dispo ))
    local pourcentage=0
    if [ "$total" -gt 0 ]; then
        pourcentage=$(( 100 * utilise / total ))
    fi

    afficher_jauge "RAM" "$pourcentage" "(${utilise} Mo utilisés sur ${total} Mo, ${dispo} Mo disponibles)"

    # Swap = mémoire "de secours" située sur le disque (lente).
    local swap_total swap_utilise
    read -r swap_total swap_utilise < <(free -m | awk '/^Swap:/ {print $2, $3}')
    if [ "${swap_total:-0}" -gt 0 ]; then
        ligne "Swap" "${swap_utilise} Mo utilisés sur ${swap_total} Mo"
    else
        ligne "Swap" "non configuré"
    fi
}

# -----------------------------------------------------------------------------
# 7. DIAGNOSTIC DISQUES
# -----------------------------------------------------------------------------

diag_disque() {
    titre "4. ESPACE DISQUE (alerte au-delà de ${SEUIL_ALERTE} %)"

    local systeme_fichiers taille utilise dispo pourcentage montage
    local trouve=0

    # "df -hP" : tailles lisibles (-h), format POSIX sur une ligne par partition (-P).
    # On exclut les systèmes de fichiers virtuels (tmpfs, etc.) qui n'ont pas d'intérêt ici.
    # "tail -n +2" retire la ligne d'en-tête.
    # "< <(...)" permet de lire la sortie d'une commande dans la boucle sans
    # créer de sous-shell (sinon le compteur d'alertes serait perdu).
    while read -r systeme_fichiers taille utilise dispo pourcentage montage; do
        pourcentage="${pourcentage%\%}"                    # "85%" -> "85"
        [[ "$pourcentage" =~ ^[0-9]+$ ]] || continue       # ignore les lignes non numériques
        trouve=1
        afficher_jauge "$montage" "$pourcentage" "(${utilise} utilisés sur ${taille}, ${dispo} libres)"
    done < <(df -hP -x tmpfs -x devtmpfs -x squashfs -x overlay 2>/dev/null | tail -n +2)

    if [ "$trouve" -eq 0 ]; then
        info "Aucune partition à afficher."
    fi
}

# -----------------------------------------------------------------------------
# 8. DIAGNOSTIC RÉSEAU
# -----------------------------------------------------------------------------

# Affiche l'IP locale : celle utilisée pour sortir vers Internet.
obtenir_ip_locale() {
    local ip_locale
    # "ip route get" indique par quelle interface/IP partirait un paquet vers 8.8.8.8.
    # On extrait le mot qui suit "src".
    ip_locale="$(ip route get "$IP_INTERNET" 2>/dev/null \
        | awk '{for (i = 1; i <= NF; i++) if ($i == "src") {print $(i + 1); exit}}')"
    # Plan B : première adresse renvoyée par "hostname -I".
    if [ -z "$ip_locale" ]; then
        ip_locale="$(hostname -I 2>/dev/null | awk '{print $1}')"
    fi
    echo "$ip_locale"
}

# Affiche l'adresse de la passerelle par défaut (le routeur / la box).
obtenir_passerelle() {
    ip route show default 2>/dev/null | awk '/^default/ {print $3; exit}'
}

diag_reseau() {
    titre "5. INTERFACES RÉSEAU"

    # "ip -br addr" : affichage "brief" (une ligne par interface : nom, état, adresses).
    printf "  %-16s %-10s %s\n" "INTERFACE" "STATUT" "ADRESSES"
    ip -br addr 2>/dev/null | awk '{ printf "  %-16s %-10s", $1, $2;
                                     for (i = 3; i <= NF; i++) printf " %s", $i;
                                     printf "\n" }'
    echo

    local ip_locale passerelle serveurs_dns
    ip_locale="$(obtenir_ip_locale)"
    passerelle="$(obtenir_passerelle)"
    serveurs_dns="$(awk '/^nameserver/ {printf "%s%s", sep, $2; sep = ", "}' /etc/resolv.conf 2>/dev/null)"

    ligne "Adresse IP locale" "${ip_locale:-non trouvée}"
    ligne "Passerelle" "${passerelle:-aucune}"
    ligne "Serveur(s) DNS" "${serveurs_dns:-aucun}"
}

# -----------------------------------------------------------------------------
# 9. TESTS DE CONNECTIVITÉ
# -----------------------------------------------------------------------------

# Teste un ping vers une cible. Arguments : $1 = adresse IP, $2 = description.
# Retourne 0 si la cible répond, 1 sinon.
tester_ping() {
    local cible="$1"
    local description="$2"
    local sortie latence

    # -c 3 : 3 paquets, -W 2 : on attend 2 secondes maximum chaque réponse.
    if sortie="$(ping -c 3 -W 2 "$cible" 2>&1)"; then
        # La dernière ligne ressemble à : rtt min/avg/max/mdev = 11.2/12.3/13.4/0.8 ms
        # En découpant avec "/", la latence moyenne est dans le 5e champ.
        latence="$(echo "$sortie" | awk -F'/' '/^(rtt|round-trip)/ {print $5}')"
        ok "${description} (${cible}) : joignable, latence moyenne ${latence:-?} ms"
        return 0
    else
        alerte "${description} (${cible}) : injoignable"
        return 1
    fi
}

# Teste la résolution de nom (DNS) : "google.com" -> adresse IP.
tester_dns() {
    local ip_resolue
    # "getent" utilise la configuration DNS du système, comme les vraies applications.
    # "timeout 5" évite d'attendre indéfiniment si le DNS ne répond pas.
    ip_resolue="$(timeout 5 getent ahostsv4 "$DOMAINE_TEST" 2>/dev/null | awk 'NR == 1 {print $1}')"

    if [ -n "$ip_resolue" ]; then
        ok "Résolution DNS de ${DOMAINE_TEST} : ${ip_resolue}"
        return 0
    else
        alerte "Résolution DNS de ${DOMAINE_TEST} : échec"
        return 1
    fi
}

diag_connectivite() {
    titre "6. TESTS DE CONNECTIVITÉ"

    local passerelle
    passerelle="$(obtenir_passerelle)"

    local etat_passerelle="echec" etat_internet="echec" etat_dns="echec"

    # Test 1 : la passerelle (réseau local).
    if [ -n "$passerelle" ]; then
        tester_ping "$passerelle" "Passerelle par défaut" && etat_passerelle="ok"
    else
        alerte "Aucune passerelle par défaut configurée"
    fi

    # Test 2 : Internet (par adresse IP, sans dépendre du DNS).
    tester_ping "$IP_INTERNET" "Internet (DNS Google)" && etat_internet="ok"

    # Test 3 : le DNS.
    tester_dns && etat_dns="ok"

    # Petite analyse : on déduit d'où vient la panne selon les résultats.
    echo
    if [ "$etat_passerelle" = "echec" ] && [ -n "$passerelle" ]; then
        info "La passerelle ne répond pas : vérifiez le câble, le Wi-Fi ou le routeur."
    elif [ "$etat_internet" = "echec" ]; then
        info "Réseau local OK mais pas d'accès Internet : problème côté box / opérateur."
    elif [ "$etat_dns" = "echec" ]; then
        info "Internet joignable mais DNS en échec : vérifiez /etc/resolv.conf."
    elif [ "$etat_passerelle" = "ok" ] && [ "$etat_internet" = "ok" ] && [ "$etat_dns" = "ok" ]; then
        info "Connectivité complète : réseau local, Internet et DNS fonctionnent."
    fi
}

# -----------------------------------------------------------------------------
# 10. PORTS TCP EN ÉCOUTE
# -----------------------------------------------------------------------------

diag_ports() {
    titre "7. PORTS TCP EN ÉCOUTE"

    # "ss -tlnp" : t = TCP, l = en écoute (listening), n = numérique, p = processus.
    # Sans les droits root, la colonne "processus" reste vide.
    local nb_ports
    nb_ports="$(ss -tln 2>/dev/null | tail -n +2 | wc -l)"

    printf "  %-8s %-26s %s\n" "PORT" "ADRESSE" "PROCESSUS"

    # Pour chaque ligne de ss, on découpe les colonnes et on reformate :
    #   adresse_locale = "0.0.0.0:22"  ->  port = "22"  et  adresse = "0.0.0.0"
    ss -tlnp 2>/dev/null | tail -n +2 | while read -r _ _ _ adresse_locale _ processus; do
        port="${adresse_locale##*:}"       # tout ce qui suit le dernier ":"
        adresse="${adresse_locale%:*}"     # tout ce qui précède le dernier ":"
        # Le nom du processus est entre guillemets : users:(("sshd",pid=812,fd=3))
        nom="$(echo "$processus" | grep -o '"[^"]*"' | head -n1 | tr -d '"')"
        printf "  %-8s %-26s %s\n" "$port" "$adresse" "${nom:--}"
    done | sort -n    # tri numérique par numéro de port

    echo
    ligne "Total" "${nb_ports} port(s) en écoute"

    if [ "$(id -u)" -ne 0 ]; then
        info "Lancez le script avec sudo pour afficher les noms de processus."
    fi
}

# -----------------------------------------------------------------------------
# 11. EN-TÊTE ET RÉSUMÉ
# -----------------------------------------------------------------------------

afficher_entete() {
    echo "${BLEU}============================================================${RESET}"
    echo "${BLEU}   DIAGNOSTIC SYSTÈME ET RÉSEAU - linux-sys-net-diag${RESET}"
    echo "${BLEU}============================================================${RESET}"
    ligne "Date" "$(date '+%d/%m/%Y %H:%M:%S')"
    ligne "Utilisateur" "$(whoami)"
}

afficher_resume() {
    titre "RÉSUMÉ"
    if [ "$NB_PROBLEMES" -eq 0 ]; then
        echo "  ${VERT}Aucun problème détecté.${RESET}"
    else
        echo "  ${ROUGE}${NB_PROBLEMES} problème(s) détecté(s) : voir les lignes [ALERTE] ci-dessus.${RESET}"
    fi
}

# Enchaîne tous les diagnostics. Retourne 0 si tout va bien, 1 s'il y a des alertes.
lancer_diagnostic() {
    afficher_entete
    diag_systeme
    diag_cpu
    diag_ram
    diag_disque
    diag_reseau
    diag_connectivite
    diag_ports
    afficher_resume

    # Le code de retour de la fonction = celui de la dernière commande :
    # "[ ... ]" renvoie 0 (vrai) s'il n'y a aucun problème, sinon 1 (faux).
    [ "$NB_PROBLEMES" -eq 0 ]
}

# -----------------------------------------------------------------------------
# 12. VÉRIFICATIONS PRÉALABLES ET LANCEMENT
# -----------------------------------------------------------------------------

afficher_aide() {
    echo "Usage : ./diag.sh [-h]"
    echo
    echo "Diagnostic système et réseau d'une machine Linux."
    echo "Le rapport est affiché à l'écran et enregistré dans logs/."
    echo "Astuce : sudo ./diag.sh affiche aussi les processus qui écoutent sur les ports."
}

# Vérifie que toutes les commandes nécessaires sont installées.
verifier_prerequis() {
    local manquantes=()
    local cmd
    for cmd in "${COMMANDES_REQUISES[@]}"; do
        if ! command -v "$cmd" > /dev/null 2>&1; then
            manquantes+=("$cmd")
        fi
    done

    if [ "${#manquantes[@]}" -gt 0 ]; then
        echo "Erreur : commande(s) manquante(s) : ${manquantes[*]}" >&2
        echo "Sous Debian/Ubuntu : sudo apt install iproute2 iputils-ping procps libc-bin coreutils" >&2
        exit 2
    fi
}

main() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        afficher_aide
        exit 0
    fi

    verifier_prerequis

    # Création du dossier logs/ s'il n'existe pas (-p : pas d'erreur s'il existe déjà).
    if ! mkdir -p "$DOSSIER_LOGS"; then
        echo "Erreur : impossible de créer le dossier ${DOSSIER_LOGS}" >&2
        exit 2
    fi

    # On lance le diagnostic et on envoie le résultat À LA FOIS :
    #   - à l'écran, et
    #   - dans le fichier de log (grâce à la commande "tee").
    # "2>&1" redirige aussi les messages d'erreur vers le même flux.
    lancer_diagnostic 2>&1 | tee "$FICHIER_LOG"

    # PIPESTATUS[0] = code de retour de lancer_diagnostic (et non celui de tee).
    local code_retour="${PIPESTATUS[0]}"

    # On retire du log les codes couleur (invisibles à l'écran mais illisibles
    # dans un fichier texte).
    sed -i 's/\x1b\[[0-9;]*m//g' "$FICHIER_LOG"

    echo
    echo "Rapport enregistré dans : ${FICHIER_LOG}"
    exit "$code_retour"
}

main "$@"
