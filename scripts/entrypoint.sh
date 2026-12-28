#!/bin/bash

# Clear the healthcheck's "has been ready" marker so a restarted container re-proves readiness from
# scratch. The marker lives in the container's writable layer, which survives `docker restart` and
# every restart-policy restart, so without this the first probe after a restart reports healthy as
# soon as Jetty is listening -- before the engine starts and before the startup deploy -- and
# releases anything gated on `depends_on: service_healthy` into the not-ready window.
# Logged only when a marker was actually there, so the line means "this is a restart" rather than
# being printed on every boot. Matches what the DHI bootstrap reports, so the acceptance suite can
# assert the same thing on both images instead of tolerating a launcher difference.
BL_HEALTH_MARKER_PATH="${BL_HEALTH_MARKER:-/tmp/.bridgelink-was-ready}"
if [ -e "$BL_HEALTH_MARKER_PATH" ]; then
  rm -f "$BL_HEALTH_MARKER_PATH" 2>/dev/null || true
  echo "Cleared stale healthcheck marker $BL_HEALTH_MARKER_PATH (restart)"
fi

# Files to be modified
PROPERTIES_FILE="/opt/bridgelink/conf/mirth.properties"
VMOPTIONS_FILE="/opt/bridgelink/blserver.vmoptions"
SERVER_ID_FILE="/opt/bridgelink/appdata/server.id"
KEYSTORE_FILE="/opt/bridgelink/appdata/keystore.jks"
EXTENSIONS_DIR="/opt/bridgelink/extensions"
# Not on any classpath. A channel reaches these jars through a Directory Resource that points at this
# folder and is selected on that channel.
CUSTOM_JARS_DIR="/opt/bridgelink/custom-jars"
S3_CUSTOM_JARS_DIR="/opt/bridgelink/S3_custom-jars"
APPDATA_DIR="/opt/bridgelink/appdata"

# A download link as the log may show it: without its query string, fragment and user part, which can
# hold a signature or a password. The hardened image's bootstrap has the same in printableUrl.
printable_url() {
  local scheme="" rest="$1" host path
  if [[ "$1" =~ ^([^:/?#@]*://)(.*)$ ]]; then
    scheme="${BASH_REMATCH[1]}" rest="${BASH_REMATCH[2]}"
  fi
  host="${rest%%[/?#]*}"
  path="${rest:${#host}}"
  # A raw / ? or # in a password ends the host early, so nothing here is sure to be the host.
  if [[ "$host" == *[:@]* && "$path" == *@* ]]; then
    echo "${scheme}(hidden)"
  else
    echo "${scheme}${host##*@}${path%%[?#]*}"
  fi
}

# Function to update a property in the file
update_property() {
  local file=$1
  local property=$2
  local value=$3
  if [ ! -z "$value" ]; then
    # Escape what sed would read as syntax in the replacement below: the backslash, "&", and both
    # delimiters used ("/" and "|"). An unescaped "|" ends the s||| expression early, sed fails, and
    # the property keeps its old value -- an empty database password, for a generated one.
    value_escaped=$(sed 's/[\/&|]/\\&/g' <<<"$value")
    # Check if the property is 'vmoptions' for updating the -Xmx value
    if [[ "$property" == "vmoptions" ]]; then
      # Append 'm' to the value (e.g., 256 becomes 256m)
      value_escaped="${value_escaped}m"
      # Use sed to update the -Xmx line in the VM options file
      if grep -q "^[-]Xmx[0-9]*[kKmMgG]" "$file"; then
        sed -i "s|^-Xmx[0-9]*[kKmMgG]|-Xmx${value_escaped}|" "$file"
      else
        echo "-Xmx${value_escaped}" >> "$file"
      fi
    else
      # Handle other properties as usual. Matches "key=value" as well as "key = value": appending a
      # second line instead would leave the server reading the first, because it takes the FIRST of
      # duplicate keys, while everything here reads the last.
      local key_re="${property//./\\.}"
      if grep -q "^[[:space:]]*${key_re}[[:space:]]*=" "$file"; then
        sed -i "s|^[[:space:]]*${key_re}[[:space:]]*=.*|${property} = ${value_escaped}|" "$file"
      else
        # The escaped form on purpose: mirth.properties is read as a Java properties file, which
        # drops a backslash before any other character, and keeping "\\" stops a "\n" or "\t" in a
        # password being read as a newline or tab.
        echo "${property} = ${value_escaped}" >>"$file"
      fi
    fi
  fi
}

apply_mp_vmoptions() {
  IFS=',' read -ra OPTIONS <<< "$MP_VMOPTIONS"

  sed -i -e '$a\' "$VMOPTIONS_FILE"
  for raw_opt in "${OPTIONS[@]}"; do
    opt=$(echo "$raw_opt" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    opt=$(echo "$opt" | sed -E 's/[[:space:]]*=[[:space:]]*/=/g')

    if [[ "$opt" =~ ^[0-9]+$ ]]; then
      update_property "$VMOPTIONS_FILE" "vmoptions" "$opt"
    else
      # Quote the string to handle odd characters safely
      if ! grep -Fxq -- "$opt" "$VMOPTIONS_FILE"; then
        echo "$opt" >> "$VMOPTIONS_FILE"
      fi
    fi
  done
  sed -i -e '$a\' "$VMOPTIONS_FILE"
}

# Check and write SERVER_ID to the specified file
if [ ! -z "$SERVER_ID" ]; then
  echo -e "server.id = ${SERVER_ID//\//\\/}" > "$SERVER_ID_FILE"
fi


# Check if CUSTOM_VMOPTIONS environment variable is set and not empty
if [[ -n "$CUSTOM_VMOPTIONS" ]]; then
    echo "Downloading custom vmoptions from: $(printable_url "$CUSTOM_VMOPTIONS")"

    # Create directory if it doesn't exist
    mkdir -p "$(dirname "$VMOPTIONS_FILE")"

    CURL_OPTS="-sSLf"
    [ "${ALLOW_INSECURE}" = "true" ] && CURL_OPTS="-ksSLf"

    # Download and overwrite the target file
    curl --silent --show-error ${CURL_OPTS} "$CUSTOM_VMOPTIONS" -o "$VMOPTIONS_FILE"

    # Check if download succeeded
    if [[ $? -eq 0 ]]; then
        echo "Successfully downloaded and saved to $VMOPTIONS_FILE"
    else
        echo "Failed to download the vmoptions from $(printable_url "$CUSTOM_VMOPTIONS")"
        exit 1
    fi
else
    echo "CUSTOM_VMOPTIONS is not set. Skipping vmoptions download."
fi

# Check if CUSTOM_PROPERTIES environment variable is set and not empty
if [[ -n "$CUSTOM_PROPERTIES" ]]; then
    echo "Downloading custom mirth.properties from: $(printable_url "$CUSTOM_PROPERTIES")"

    # Create target directory if it doesn't exist
    mkdir -p "$(dirname "$PROPERTIES_FILE")"

    CURL_OPTS="-sSLf"
    [ "${ALLOW_INSECURE}" = "true" ] && CURL_OPTS="-ksSLf"

    # Download the file and overwrite the target
    curl --silent --show-error ${CURL_OPTS} "$CUSTOM_PROPERTIES" -o "$PROPERTIES_FILE"

    # Verify download success
    if [[ $? -eq 0 ]]; then
        echo "Successfully downloaded and saved to $PROPERTIES_FILE"
    else
        echo "Failed to download from $(printable_url "$CUSTOM_PROPERTIES")"
        exit 1
    fi
else
    echo "CUSTOM_PROPERTIES is not set. Skipping mirth.properties download."
fi


# Loop over environment variables with prefix MP_
for var in $(env | grep '^MP_' | sed 's/=.*//'); do
  value=${!var}                                # Extract the value of the variable
  var_without_prefix=${var#MP_}                # Remove the MP_ prefix


  # Handle custom mapping logic for specific variables using if statement
  if [ "$var_without_prefix" == "DATABASE_RETRY_WAIT" ]; then
    # Overwrite the environment variable with the new name
    export DATABASE_CONNECTION_RETRYWAITINMILLISECONDS="$value"
    var_without_prefix="DATABASE_CONNECTION_RETRYWAITINMILLISECONDS"
  
  fi
  # Replace double underscores with dashes and single underscores with dots
  property=$(echo "$var_without_prefix" | tr '[:upper:]' '[:lower:]' | sed 's/__/-/g; s/_/./g')

  # Correct camelCase properties mangled by lowercasing above
  case "$var_without_prefix" in
    SERVER_ALLOWROOT) property="server.allowRoot" ;;
  esac


  # Choose file to update
  if [ "$var_without_prefix" == "VMOPTIONS" ]; then
    apply_mp_vmoptions
  else
    update_property "$PROPERTIES_FILE" "$property" "$value"
  fi
done


# # Download and extract extensions if EXTENSIONS_DOWNLOAD is set
if [ -n "${EXTENSIONS_DOWNLOAD}" ]; then
  echo "Downloading extensions"
  cd ${EXTENSIONS_DIR}

  CURL_OPTS="-sSLf"
  [ "${ALLOW_INSECURE}" = "true" ] && CURL_OPTS="-ksSLf"

  # Split URLs by space and iterate over them
  IFS=',' read -r -a urls <<< "${EXTENSIONS_DOWNLOAD}"
  for url in "${urls[@]}"; do
    shown=$(printable_url "$url")
    echo "Downloading from $shown"
    # Extract filename from URL
    filename=$(basename "$url")
    curl ${CURL_OPTS} "${url}" -o "$filename" || { echo "Problem with extensions download from $shown"; continue; }

    echo "Extracting contents of $(basename "$shown")"

    jar xf "$filename" || { echo "Problem extracting contents of $(basename "$shown")"; continue; }
    rm "$filename"
  done
fi

# Download and extract jars if CUSTOM_JARS_DOWNLOAD is set
if [ -n "${CUSTOM_JARS_DOWNLOAD}" ]; then
  echo "Downloading jars"

  mkdir -p ${CUSTOM_JARS_DIR}

  cd ${CUSTOM_JARS_DIR}

  CURL_OPTS="-sSLf"
  [ "${ALLOW_INSECURE}" = "true" ] && CURL_OPTS="-ksSLf"

  # Split URLs by space and iterate over them
  IFS=',' read -r -a urls <<< "${CUSTOM_JARS_DOWNLOAD}"
  for url in "${urls[@]}"; do
    shown=$(printable_url "$url")
    echo "Downloading from $shown"
    # Extract filename from URL
    filename=$(basename "$url")
    curl ${CURL_OPTS} "${url}" -o "$filename" || { echo "Problem with jars download from $shown"; continue; }

    jar xf "$filename" || { echo "Problem extracting contents of $(basename "$shown")"; continue; }
    rm "$filename"
  done
fi

# Create the appdata directory if it doesn't exist
mkdir -p "$APPDATA_DIR"

# Only attempt download if the environment variable is set
if [ -n "$KEYSTORE_DOWNLOAD" ]; then
    # Create the appdata directory if it doesn't exist
    mkdir -p "$APPDATA_DIR"

    # Download the keystore file quietly. ALLOW_INSECURE is honored here for the same reason it is
    # honored by the three download knobs above: the documented contract (README, CLAUDE.md) says
    # it covers the keystore pull, and the DHI bootstrap already does. This call site was the only
    # one missing it, so a self-signed keystore host worked on the hardened image and failed here
    # (IRT-2015).
    CURL_OPTS="-sSLf"
    [ "${ALLOW_INSECURE}" = "true" ] && CURL_OPTS="-ksSLf"
    echo "Downloading keystore from: $(printable_url "$KEYSTORE_DOWNLOAD")"
    curl ${CURL_OPTS} "$KEYSTORE_DOWNLOAD" -o "$KEYSTORE_FILE"

    # Check if the download was successful
    if [ $? -eq 0 ]; then
        echo "Keystore successfully downloaded to: $KEYSTORE_FILE"
    else
        echo "Failed to download the keystore."
        exit 1
    fi
else
    echo "KEYSTORE_DOWNLOAD is not set. Skipping keystore download."
fi



# merge the user's secret mirth.properties
# takes a whole mirth.properties file and merges line by line with /opt/bridgelink/conf/mirth.properties
if [ -f /run/secrets/mirth_properties ]; then

    # add new line in case /opt/bridgelinkconf/mirth.properties doesn't end with one
    echo "" >> /opt/bridgelink/conf/mirth.properties
    # Loop through each line in the source properties file
    while IFS='=' read -r key value; do
        # Skip empty lines or comments
        [[ -z "$key" || "$key" == \#* ]] && continue

        # Escape special characters for use in sed
        escaped_key=$(printf '%s\n' "$key" | sed 's/[.[\*^$/]/\\&/g')
        escaped_value=$(printf '%s\n' "$value" | sed 's/[\/&]/\\&/g')

        if grep -q "^$escaped_key\s*=" "$PROPERTIES_FILE"; then
            # Key exists – replace value
            sed -i "s/^$escaped_key\s*=.*/$key = $escaped_value/" "$PROPERTIES_FILE"
        else
            # Key doesn't exist – append to bottom
            echo -e "\n$key = $value" >> "$PROPERTIES_FILE"
        fi
    done < "/run/secrets/mirth_properties"
fi


# merge the user's secret vmoptions
# takes a whole blserver.vmoptions file and merges line by line with /opt/bridgelink/blserver.vmoptions
if [ -f /run/secrets/blserver_vmoptions ]; then
    (cat /run/secrets/blserver_vmoptions ; echo "") >> /opt/bridgelink/blserver.vmoptions
fi

# ---- Keystore passwords -----------------------------------------------------------------------
# On first start the server replaces the default keystore passwords with random ones and saves them
# in conf/mirth.properties. conf/ is in the container's writable layer, but the keystore is in
# appdata, which is a volume -- so a recreated container (`docker compose up` after pulling a new
# image, --force-recreate) is back on the defaults, cannot open its own keystore, and runs without
# its web server while still logging "server successfully started". `docker restart` keeps conf/,
# which is why it only shows up on recreate.
#
# So the passwords are generated here instead, saved next to the keystore, and applied on every
# start; the server never sees the defaults and never generates its own. "Default" means exactly
# what it means to the server (DefaultConfigurationController): the storepass/keypass PAIR matches
# one of these. Anything else was configured by the user -- MP_KEYSTORE_*, CUSTOM_PROPERTIES or the
# mirth_properties secret, even just one of the two -- and is left alone.
# Must stay in step with BridgeLinkBootstrap.manageKeystorePasswords().
KEYSTORE_PASSWORDS_FILE="$APPDATA_DIR/keystore-passwords.properties"
DEFAULT_KEYSTORE_PASSWORD_PAIRS="81uWxplDtB:81uWxplDtB nfHbaNFacIhQ:tdW6edezNbmd"

get_property() {  # <file> <key> -> the last value for key, surrounding whitespace trimmed
  grep -E "^[[:space:]]*${2//./\\.}[[:space:]]*=" "$1" 2>/dev/null | tail -1 \
    | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//'
}

is_default_keystore_pair() {  # <storepass> <keypass>
  local pair
  for pair in $DEFAULT_KEYSTORE_PASSWORD_PAIRS; do
    [ "$1:$2" = "$pair" ] && return 0
  done
  return 1
}

random_password() { LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 24; }

print_lost_keystore_password_help() {
  cat >&2 <<EOF
ERROR: $KEYSTORE_FILE exists, but no known password opens it, so the server
cannot open it and would start without its web server.

Usually the keystore was created by a container from an earlier image, which kept the keystore's
random passwords inside the container rather than in appdata, so they were lost when the container
was recreated. It can also be a keystore supplied through KEYSTORE_DOWNLOAD or restored from a
backup while MP_KEYSTORE_STOREPASS and MP_KEYSTORE_KEYPASS are not set, or one whose passwords were
changed from the Administrator, which saves the new passwords inside the container only.

To recover, do one of the following:
  * Set MP_KEYSTORE_STOREPASS and MP_KEYSTORE_KEYPASS to the keystore's passwords. To read them
    from an old container that still exists (docker ps -a), copy out its settings with
      docker cp <old-container>:/opt/bridgelink/conf/mirth.properties ./old-mirth.properties
    and use the keystore.storepass and keystore.keypass values in that file.
  * If nothing encrypted needs to be kept, delete appdata/keystore.jks and start again. A new
    keystore is created and its passwords are saved in appdata/keystore-passwords.properties.
    The keystore holds the server's TLS certificate and data-encryption key, so anything encrypted
    with the old key cannot be read afterwards.
EOF
}

keystore_opens() {  # <type> <storepass>; the password goes through the environment, not argv
  KEYSTORE_CHECK_PASS="$2" keytool -list -storetype "$1" -storepass:env KEYSTORE_CHECK_PASS \
    -keystore "$KEYSTORE_FILE" >/dev/null 2>&1
}

manage_keystore_passwords() {
  local storepass keypass keystore_type saved_storepass="" saved_keypass="" have_saved=0
  storepass="$(get_property "$PROPERTIES_FILE" keystore.storepass)"
  keypass="$(get_property "$PROPERTIES_FILE" keystore.keypass)"
  is_default_keystore_pair "$storepass" "$keypass" || return 0

  # Only the stock location is managed: anything else was placed by the user, who owns its passwords.
  # The single-quoted ${dir.appdata} is the literal text the stock mirth.properties carries.
  # shellcheck disable=SC2016
  if [ "$(get_property "$PROPERTIES_FILE" keystore.path)" != '${dir.appdata}/keystore.jks' ] \
     || [ "$(get_property "$PROPERTIES_FILE" dir.appdata)" != "appdata" ]; then
    echo "keystore.path or dir.appdata has been changed; not managing the keystore passwords."
    return 0
  fi

  if [ -e "$KEYSTORE_PASSWORDS_FILE" ]; then
    if [ ! -r "$KEYSTORE_PASSWORDS_FILE" ]; then
      echo "ERROR: $KEYSTORE_PASSWORDS_FILE cannot be read by this container (UID $(id -u))." \
           "appdata must be owned by the user the image runs as." >&2
      exit 1
    fi
    saved_storepass="$(get_property "$KEYSTORE_PASSWORDS_FILE" keystore.storepass)"
    saved_keypass="$(get_property "$KEYSTORE_PASSWORDS_FILE" keystore.keypass)"
    if [ -z "$saved_storepass" ] || [ -z "$saved_keypass" ]; then
      echo "ERROR: $KEYSTORE_PASSWORDS_FILE does not contain both keystore.storepass and keystore.keypass." >&2
      exit 1
    fi
    have_saved=1
  fi

  if [ -e "$KEYSTORE_FILE" ]; then
    # Nothing is applied unless it actually opens this keystore: the saved passwords can be stale (a
    # keystore later supplied through KEYSTORE_DOWNLOAD, or restored without its password file), and
    # applying them blind would bring back the very failure this exists to prevent.
    keystore_type="$(get_property "$PROPERTIES_FILE" keystore.type)"
    keystore_type="${keystore_type:-JCEKS}"
    if [ "$have_saved" = "1" ] && keystore_opens "$keystore_type" "$saved_storepass"; then
      echo "Using the keystore passwords saved in $KEYSTORE_PASSWORDS_FILE."
      storepass="$saved_storepass"
      keypass="$saved_keypass"
    elif keystore_opens "$keystore_type" "$storepass"; then
      echo "$KEYSTORE_FILE opens with the default password; leaving its passwords as they are."
      return 0
    else
      print_lost_keystore_password_help
      exit 1
    fi
  elif [ "$have_saved" = "1" ]; then
    echo "Using the keystore passwords saved in $KEYSTORE_PASSWORDS_FILE for a new keystore."
    storepass="$saved_storepass"
    keypass="$saved_keypass"
  else
    storepass="$(random_password)"
    keypass="$(random_password)"
    # Written whole and then renamed, so an interrupted first start cannot leave a half-written file
    # that a later start would trust.
    rm -f "$KEYSTORE_PASSWORDS_FILE.tmp"
    if ! ( umask 077 && printf '%s\n' \
             "# Passwords for keystore.jks in this directory, generated on the container's first start." \
             "# Keep this file with keystore.jks: the keystore cannot be opened without it." \
             "keystore.storepass=$storepass" "keystore.keypass=$keypass" \
             > "$KEYSTORE_PASSWORDS_FILE.tmp" ) \
       || ! mv -f "$KEYSTORE_PASSWORDS_FILE.tmp" "$KEYSTORE_PASSWORDS_FILE"; then
      echo "ERROR: could not save the keystore passwords to $KEYSTORE_PASSWORDS_FILE." >&2
      exit 1
    fi
    echo "Generated keystore passwords and saved them to $KEYSTORE_PASSWORDS_FILE."
  fi

  update_property "$PROPERTIES_FILE" keystore.storepass "$storepass"
  update_property "$PROPERTIES_FILE" keystore.keypass "$keypass"
}

manage_keystore_passwords

# Enable nullglob so *.zip returns empty if no matches
shopt -s nullglob
zip_files=("/opt/bridgelink/custom-extensions"/*.zip)
shopt -u nullglob

# Check if zip_files array has any files
if [ ${#zip_files[@]} -gt 0 ]; then
  for zip_file in "${zip_files[@]}"; do
    (cd "$EXTENSIONS_DIR" && jar xf "$zip_file")
  done
fi

cd /opt/bridgelink

exec "$@"







