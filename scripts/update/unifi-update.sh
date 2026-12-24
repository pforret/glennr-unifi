#!/bin/bash

# UniFi Network Application Easy Update Script.
# Script          | UniFi Network Easy Update Script
# Version         | 9.9.9
# Script Version  | 10.8.9
# Author          | Glenn Rietveld
# Email           | glennrietveld8@hotmail.nl
# Website         | https://GlennR.nl

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                           Color Codes                                                                                           #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

RESET='\033[0m'
YELLOW='\033[1;33m'
WHITE_R='\033[39m' # Same as GRAY_R for terminals with white background.
GRAY_R='\033[39m'
RED='\033[1;31m' # Light Red.
GREEN='\033[1;32m' # Light Green.

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                           Script Lock                                                                                           #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

eus_lock_init_paths() {
  local lock_base_dir=""
  if [[ -d "/run/lock" && -w "/run/lock" ]]; then
    lock_base_dir="/run/lock"
  elif [[ -d "/var/lock" && -w "/var/lock" ]]; then
    lock_base_dir="/var/lock"
  else
    lock_base_dir="/tmp"
  fi
  EUS_LOCK_FILE="${lock_base_dir}/${script_name_safe}.lock"
  EUS_LOCK_META="${lock_base_dir}/${script_name_safe}.lock.meta"
}

eus_lock_cleanup() {
  if [[ "${EUS_LOCK_ACQUIRED}" == "true" ]]; then
    rm -f "${EUS_LOCK_META}" "${EUS_LOCK_FILE}" 2> /dev/null || true
    if [[ -n "${EUS_LOCK_FD}" ]]; then
      eval "exec ${EUS_LOCK_FD}>&-"
    fi
    EUS_LOCK_ACQUIRED="false"
  fi
}

eus_exit() {
  local exit_code="${1:-0}"
  if declare -f eus_apt_sha1_disable &>/dev/null; then eus_apt_sha1_disable; fi
  if [[ "${EUS_LOCK_ACQUIRED}" == "true" ]]; then eus_lock_cleanup; fi
  exit "${exit_code}"
}

eus_lock_set_traps() {
  trap 'eus_exit 0' EXIT
  trap 'eus_exit 130' INT
  trap 'eus_exit 143' TERM
}

eus_lock_write_metadata() {
  local now_epoch now_human tty_value cmdline_value pgid_value
  now_epoch="$(date +%s)"
  now_human="$(date +%F-%T.%6N)"
  tty_value="$(ps -p $$ -o tty= 2> /dev/null | xargs)"
  cmdline_value="$(ps -p $$ -o args= 2> /dev/null)"
  if command -v ps > /dev/null 2>&1; then
    pgid_value="$(ps -o pgid= -p "$$" 2> /dev/null | xargs)"
  fi
  cat > "${EUS_LOCK_META}" <<EOF
pid=$$
ppid=$PPID
pgid=${pgid_value}
user=$(id -un 2> /dev/null)
tty=${tty_value:-unknown}
started_epoch=${now_epoch}
started_human=${now_human}
script=${script_file_name}
cmdline=${cmdline_value}
EOF
}

eus_lock_read_metadata() {
  [[ -f "${EUS_LOCK_META}" ]] || return 0
  while IFS='=' read -r key value; do
    value="${value%\"}"
    value="${value#\"}"
    value="${value%\'}"
    value="${value#\'}"
    case "${key}" in
      pid) eus_lock_holder_pid="${value}" ;;
      pgid) eus_lock_holder_pgid="${value}" ;;
      user) eus_lock_holder_user="${value}" ;;
      tty) eus_lock_holder_tty="${value}" ;;
      started_epoch) eus_lock_holder_started_epoch="${value}" ;;
      started_human) eus_lock_holder_started_human="${value}" ;;
      script) eus_lock_holder_script="${value}" ;;
      cmdline) eus_lock_holder_cmdline="${value}" ;;
    esac
  done < "${EUS_LOCK_META}"
}

eus_lock_holder_is_alive() {
  eus_lock_read_metadata
  if [[ -n "${eus_lock_holder_pid}" ]] && kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
    return 0
  fi
  return 1
}

eus_lock_get_holder_pgid() {
  eus_lock_read_metadata
  if [[ -n "${eus_lock_holder_pgid}" ]]; then
    printf '%s\n' "${eus_lock_holder_pgid}"
    return 0
  fi
  if ! command -v ps > /dev/null 2>&1; then
    return 1
  fi
  if [[ -n "${eus_lock_holder_pid}" ]] && kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
    ps -o pgid= -p "${eus_lock_holder_pid}" 2> /dev/null | xargs
    return 0
  fi
  return 1
}

eus_lock_is_stalled() {
  local now last diff
  [[ -f "${EUS_LOCK_META}" ]] || return 1
  now="$(date +%s)"
  if command -v stat > /dev/null 2>&1; then
    last="$(stat -c %Y "${EUS_LOCK_META}" 2> /dev/null || echo 0)"
  else
    return 1
  fi
  [[ "${last}" =~ ^[0-9]+$ ]] || return 1
  diff=$((now - last))
  [[ "${diff}" -gt "${EUS_LOCK_STALL_SECONDS}" ]]
}

eus_lock_try_reacquire() {
  for _ in {1..10}; do
    if flock -n "${EUS_LOCK_FD}"; then
      return 0
    fi
    sleep 1
  done
  return 1
}

eus_lock_print_holder_message() {
  local now_epoch runtime_seconds runtime_human holder_pgid
  now_epoch="$(date +%s)"
  runtime_human="unknown"
  holder_pgid="$(eus_lock_get_holder_pgid 2> /dev/null || true)"
  if [[ -n "${eus_lock_holder_started_epoch}" && "${eus_lock_holder_started_epoch}" =~ ^[0-9]+$ ]]; then
    runtime_seconds="$((now_epoch - eus_lock_holder_started_epoch))"
    runtime_human="${runtime_seconds}s"
  fi
  header_red
  echo -e "${GRAY_R}#${RESET} Another ${script_name} run is already active.\n"
  [[ -n "${eus_lock_holder_pid}" ]] && echo -e "${GRAY_R}#${RESET} PID      : ${eus_lock_holder_pid}"
  [[ -n "${holder_pgid}" ]] && echo -e "${GRAY_R}#${RESET} PGID     : ${holder_pgid}"
  [[ -n "${eus_lock_holder_user}" ]] && echo -e "${GRAY_R}#${RESET} User     : ${eus_lock_holder_user}"
  [[ -n "${eus_lock_holder_tty}" ]] && echo -e "${GRAY_R}#${RESET} TTY      : ${eus_lock_holder_tty}"
  [[ -n "${eus_lock_holder_started_human}" ]] && echo -e "${GRAY_R}#${RESET} Started  : ${eus_lock_holder_started_human}"
  [[ -n "${eus_lock_holder_script}" ]] && echo -e "${GRAY_R}#${RESET} Script   : ${eus_lock_holder_script}"
  echo -e "${GRAY_R}#${RESET} Runtime  : ${runtime_human}"
  [[ -n "${eus_lock_holder_cmdline}" ]] && echo -e "${GRAY_R}#${RESET} Command  : ${eus_lock_holder_cmdline}"
  echo ""
}

eus_lock_kill_holder() {
  local holder_pgid current_pgid
  eus_lock_read_metadata
  if [[ -z "${eus_lock_holder_pid}" ]]; then
    echo -e "${YELLOW}#${RESET} No lock holder metadata was found. Removing stale lock metadata..."
    rm -f "${EUS_LOCK_META}" 2> /dev/null || true
    return 0
  fi
  if ! kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
    echo -e "${YELLOW}#${RESET} Lock holder PID ${eus_lock_holder_pid} is no longer running. Removing stale lock metadata..."
    rm -f "${EUS_LOCK_META}" 2> /dev/null || true
    return 0
  fi
  holder_pgid="$(eus_lock_get_holder_pgid)"
  current_pgid="$(ps -o pgid= -p "$$" 2> /dev/null | xargs)"
  if [[ -z "${holder_pgid}" ]]; then
    echo -e "${RED}#${RESET} Failed to determine the process group of the active run.\n"
    return 1
  fi
  if [[ "${holder_pgid}" == "${current_pgid}" ]]; then
    echo -e "${RED}#${RESET} Refusing to terminate my own process group.\n"
    return 1
  fi
  echo -e "${YELLOW}#${RESET} Terminating older run process group ${holder_pgid} (PID ${eus_lock_holder_pid})..."
  kill -TERM -- "-${holder_pgid}" 2> /dev/null || true
  for _ in {1..15}; do
    if ! kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
      break
    fi
    sleep 1
  done
  if kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
    echo -e "${YELLOW}#${RESET} Older run did not exit after SIGTERM, sending SIGKILL to process group ${holder_pgid}..."
    kill -KILL -- "-${holder_pgid}" 2> /dev/null || true
  fi
  for _ in {1..10}; do
    if ! kill -0 "${eus_lock_holder_pid}" 2> /dev/null; then
      rm -f "${EUS_LOCK_META}" 2> /dev/null || true
      echo -e "${GREEN}#${RESET} Older run stopped successfully.\n"
      return 0
    fi
    sleep 1
  done
  echo -e "${RED}#${RESET} Failed to stop the older run process group.\n"
  return 1
}

eus_lock_menu() {
  local lock_choice=""
  while true; do
    eus_lock_holder_is_alive || true
    eus_lock_print_holder_message
    echo -e "${GRAY_R}---${RESET}\\n"
    echo -e " [   ${WHITE_R}1 ${RESET}   ]  |  Kill the active run and continue"
    echo -e " [   ${WHITE_R}2 ${RESET}   ]  |  Bypass the lock and continue (dangerous)"
    echo -e " [   ${WHITE_R}3 ${RESET}   ]  |  Exit"
    echo ""
    read -rp $'Your choice | \033[39m' lock_choice
    case "${lock_choice}" in
      1|"")
        header
        if eus_lock_kill_holder; then
          if eus_lock_try_reacquire; then
            return 0
          fi
          echo -e "${RED}#${RESET} Failed to acquire the lock after terminating the older run.\n"
        fi
        ;;
      2)
        header_red
        echo -e "${YELLOW}#${RESET} Continuing without a lock may cause unexpected failures...\n"
        script_option_bypass_lock="true"
        return 0
        ;;
      3)
        echo -e "${YELLOW}#${RESET} OK... Cancelling this run.\n"
        eus_exit 1
        ;;
      *)
        header_red
        echo -e "${GRAY_R}#${RESET} Option ${lock_choice} is not valid..."
        sleep 3
        ;;
    esac
  done
}

eus_acquire_lock() {
  eus_lock_init_paths
  if ! command -v flock > /dev/null 2>&1; then
    header_red
    echo -e "${YELLOW}#${RESET} The command \"flock\" is not available on this system..."
    echo -e "${YELLOW}#${RESET} Continuing without script locking."
    echo -e "${YELLOW}#${RESET} This may allow concurrent runs and can cause unexpected failures...\n"
    script_option_bypass_lock="true"
    return 0
  fi
  eval "exec {EUS_LOCK_FD}>\"${EUS_LOCK_FILE}\"" || {
    header_red
    echo -e "${RED}#${RESET} Failed to open lock file: ${EUS_LOCK_FILE}\n"
    eus_exit 1
  }
  trap 'rm -f "${EUS_LOCK_FILE}" "${EUS_LOCK_META}" 2>/dev/null; [[ -n "${EUS_LOCK_FD}" ]] && eval "exec ${EUS_LOCK_FD}>&-" 2>/dev/null; eus_exit 130' INT
  trap 'rm -f "${EUS_LOCK_FILE}" "${EUS_LOCK_META}" 2>/dev/null; [[ -n "${EUS_LOCK_FD}" ]] && eval "exec ${EUS_LOCK_FD}>&-" 2>/dev/null; eus_exit 143' TERM
  if flock -n "${EUS_LOCK_FD}"; then
    EUS_LOCK_ACQUIRED="true"
    eus_lock_write_metadata
    eus_lock_set_traps
    return 0
  fi
  if [[ "${script_option_skip}" == "true" ]]; then
    eus_lock_holder_is_alive || true
    eus_lock_print_holder_message
    if ! eus_lock_kill_holder; then
      header_red
      echo -e "${RED}#${RESET} Failed to stop the active run. Unable to continue with ${GREEN}--skip${RESET}.\n"
      eus_exit 1
    fi
    if ! eus_lock_try_reacquire; then
      header_red
      echo -e "${RED}#${RESET} Failed to acquire the lock after stopping the older run.\n"
      eus_exit 1
    fi
    EUS_LOCK_ACQUIRED="true"
    eus_lock_write_metadata
    eus_lock_set_traps
    return 0
  fi
  eus_lock_holder_is_alive || true
  eus_lock_menu
  if [[ "${script_option_bypass_lock}" == "true" ]]; then
    return 0
  fi
  EUS_LOCK_ACQUIRED="true"
  eus_lock_write_metadata
  eus_lock_set_traps
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                           Start Checks                                                                                          #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

eus_dir_value() {
  if uname -a | tr '[:upper:]' '[:lower:]' | grep -iq "cloudkey\\|uck\\|ubnt-mtk"; then
    eus_dir='/srv/EUS'
  elif grep -iq "UCKP\\|UCKG2\\|UCK" /usr/lib/version &> /dev/null; then
    eus_dir='/srv/EUS'
  elif "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    eus_dir='/srv/EUS'
  else
    eus_dir='/usr/lib/EUS'
  fi
}

header() {
  if [[ "${script_option_debug}" != 'true' ]]; then clear; clear; fi
  echo -e "${GREEN}#########################################################################${RESET}\\n"
}

header_red() {
  if [[ "${script_option_debug}" != 'true' ]]; then clear; clear; fi
  echo -e "${RED}#########################################################################${RESET}\\n"
}

# Exit script if not using bash.
if [ -z "$BASH_VERSION" ]; then
  script_name="$(basename "$0")"
  clear; clear; printf "\033[1;31m#########################################################################\033[0m\n"
  printf "\n\033[39m#\033[0m The script requires to be ran with bash, run the command printed below...\n"
  printf "\033[39m#\033[0m bash %s %s\n\n" "${script_name}" "$*"
  eus_exit 1
fi

# Check for root (SUDO).
if [[ "$EUID" -ne 0 ]]; then
  header_red
  echo -e "${GRAY_R}#${RESET} The script need to be run as root...\\n\\n"
  echo -e "${GRAY_R}#${RESET} For Ubuntu based systems run the command below to login as root"
  echo -e "${GREEN}#${RESET} sudo -i\\n"
  echo -e "${GRAY_R}#${RESET} For Debian based systems run the command below to login as root"
  echo -e "${GREEN}#${RESET} su\\n\\n"
  eus_exit 1
fi

# Unset environment variables.
if [[ -n "${PAGER}" ]]; then unset PAGER; fi
if [[ -n "${LESS}" ]]; then unset LESS; fi

if [[ "$(ps -p 1 -o comm=)" != 'systemd' ]]; then
  header_red
  echo -e "${YELLOW}#${RESET} This setup appears to be using \"$(ps -p 1 -o comm=)\" instead of \"systemd\"..."
  echo -e "${YELLOW}#${RESET} The script has limited functionality on \"$(ps -p 1 -o comm=)\" systems..."
  limited_functionality="true"
  sleep 10
fi

if ! "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if ! env | grep "LC_ALL\\|LANG" | grep -iq "en_US\\|C.UTF-8\\|en_GB.UTF-8" || locale 2> /dev/null | grep -iq "Cannot set" 2> /dev/null; then
    header
    echo -e "${GRAY_R}#${RESET} Your language is not set to English ( en_US ), the script will temporarily set the language to English."
    echo -e "${GRAY_R}#${RESET} Information: This is done to prevent issues in the script.."
    original_lang="$LANG"
    original_lcall="$LC_ALL"
    if [[ -e "/etc/locale.gen" ]]; then
      sed -i '/^#.*en_US.UTF-8 UTF-8/ s/^#.*\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen 2> /dev/null
      if ! grep -q '^en_US.UTF-8 UTF-8' /etc/locale.gen; then echo 'en_US.UTF-8 UTF-8' &>> /etc/locale.gen; fi
    fi
    if ! locale -a 2> /dev/null | grep -iq "en_US.UTF-8"; then locale-gen en_US.UTF-8 &> /dev/null; fi
    if locale -a 2> /dev/null | grep -iq "^C.UTF-8$"; then eus_lts="C.UTF-8"; elif locale -a 2> /dev/null | grep -iq "^en_US.UTF-8$"; then eus_lts="en_US.UTF-8"; else eus_lts="en_US.UTF-8"; fi
    export LANG="${eus_lts}" &> /dev/null
    export LC_ALL=C &> /dev/null
    set_lc_all="true"
    sleep 3
  fi
fi

get_unifi_version() {
  unifi="$("$(which dpkg)" -l | awk '$2 == "unifi" {print $3}' | sed 's/-.*//')"
  first_digit_unifi="$(echo "${unifi}" | cut -d'.' -f1)"
  second_digit_unifi="$(echo "${unifi}" | cut -d'.' -f2)"
  third_digit_unifi="$(echo "${unifi}" | cut -d'.' -f3)"
  unifi_release="$("$(which dpkg)" -l | awk '$2 == "unifi" {print $3}' | sed 's/-.*//' | sed 's/\.//g')"
}

get_uos_server_variables() {
  uos_server_web_port="$(grep -sE '^WEB_PORT=' /var/lib/uosserver/server.conf 2> /dev/null | cut -d= -f2)"
  uos_server_web_port="${uos_server_web_port:-11443}"
}

get_uos_server_version() {
  is_valid_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
  uos_version="$(grep -m1 -sE '^APP_VERSION=' /var/lib/uosserver/server.conf | cut -d= -f2 || grep -m1 -sE '^UOS_SERVER_VERSION=' /var/lib/uosserver/server.conf | cut -d= -f2)"
  if ! is_valid_version "${uos_version}"; then
    echo -e "$(date +%F-%T.%6N) | Invalid UOS version from server.conf: '${uos_version}', trying overlay version file..." &>> "${eus_dir}/logs/uos-server-variables.log"
    uos_version="$(awk -F. '{print $3"."$4"."$5; exit}' /home/uosserver/.local/share/containers/storage/volumes/uosserver_persistent/_data/.config/version 2>/dev/null)"
    if ! is_valid_version "${uos_version}"; then
      echo -e "$(date +%F-%T.%6N) | Invalid UOS version from overlay version file: '${uos_version}', trying CLI..." &>> "${eus_dir}/logs/uos-server-variables.log"
      uos_version="$(uosserver version 2>/dev/null)"
      if ! is_valid_version "${uos_version}"; then
        echo -e "$(date +%F-%T.%6N) | Invalid UOS version from CLI: '${uos_version}'..." &>> "${eus_dir}/logs/uos-server-variables.log"
        uos_version=""
      fi
    fi
  fi
  #first_digit_uos_server="$(echo "${uos_version}" | cut -d'.' -f1)"
  #second_digit_uos_server="$(echo "${uos_version}" | cut -d'.' -f2)"
  #third_digit_uos_server="$(echo "${uos_version}" | cut -d'.' -f3)"
}

uos_server_set_variables() {
  uos_server_web_port="$(grep -sE '^WEB_PORT=' /var/lib/uosserver/server.conf 2> /dev/null | cut -d= -f2)"
  uos_server_web_port="${uos_server_web_port:-11443}"
  uos_server_https_legacy_port="8443"
  uos_server_device_support_file_port="28082"
  uos_server_http_captive_portal_port="8880"
  uos_server_https_captive_portal_port="8444"
  uos_server_captive_portal_redirector_1_port="8881"
  uos_server_captive_portal_redirector_2_port="8882"
  uos_server_device_inform_port="8080"
  uos_server_remote_logger_port="5514"
  uos_server_stun_port="3478"
  uos_server_mobile_speedtest_port="6789"
  uos_server_discovery_1_port="10003"
  uos_server_discovery_2_port="11002"
  uos_server_rabbitmq_port="5671"
  uos_server_identity_hub_port="9543"
  uos_server_management_wrapper_port="11084"
}

uos_server_ports_change_support_check() {
  declare -gA port_variable_install_flag=(
    ["uos_server_web_port"]="--web-port"
  )
  declare -A uos_server_port_change_map
  uos_server_port_change_map["4.3.3"]="uos_server_web_port"
  for version in "${!uos_server_port_change_map[@]}"; do
    if version_ge "${uos_server_version}" "${version}"; then
      for uos_server_ports_variable in ${uos_server_port_change_map[${version}]}; do
        uos_server_ports_changeable+=("${uos_server_ports_variable}")
      done
    fi
  done
}

uos_server_ports_check() {
  # Check if UniFi OS Server ports are in use.
  uos_server_ports_used=("${uos_server_web_port}" "${uos_server_http_captive_portal_port}" "${uos_server_https_captive_portal_port}" "${uos_server_captive_portal_redirector_1_port}" "${uos_server_captive_portal_redirector_2_port}" "${uos_server_device_inform_port}" "${uos_server_remote_logger_port}" "${uos_server_stun_port}" "${uos_server_mobile_speedtest_port}" "${uos_server_discovery_1_port}" "${uos_server_discovery_2_port}" "${uos_server_rabbitmq_port}" "${uos_server_identity_hub_port}" "${uos_server_management_wrapper_port}")
  if ! version_ge "${uos_server_version}" "5.0.7"; then
    uos_server_ports_used+=("${uos_server_https_legacy_port}")
  fi
  if version_ge "${uos_server_version}" "5.1.15"; then
    uos_server_ports_used+=("${uos_server_device_support_file_port}")
  fi
  uos_server_ports_changeable=()
  uos_server_install_flags=()
  uos_server_ports_change_support_check
  for uos_server_port in "${!uos_server_ports_used[@]}"; do
    port="${uos_server_ports_used[${uos_server_port}]}"
    process_info="$(ss -ltnp "( sport = :${port} )" 2>/dev/null | awk 'NR>1 {print $6}' | uniq)"
    if [[ -n "${process_info}" ]]; then
      mapfile -t pids < <(echo "${process_info}" | grep -oP 'pid=\K[0-9]+' | sort -u)
      if [[ "${#uos_server_own_pids[@]}" -gt "0" ]]; then
        filtered_pids=()
        for pid in "${pids[@]}"; do
          own=false
          for own_pid in "${uos_server_own_pids[@]}"; do
            if [[ "${pid}" == "${own_pid}" ]]; then own=true; break; fi
          done
          if [[ "${own}" == "false" ]]; then filtered_pids+=("${pid}"); fi
        done
        if [[ "${#filtered_pids[@]}" -eq "0" ]]; then
          echo -e "$(date +%F-%T.%6N) | Port ${port} is in use exclusively by uosserver, skipping conflict check." &>> "${eus_dir}/logs/uos-server-ports-check.log"
          continue
        fi
        pids=("${filtered_pids[@]}")
      fi
      services=()
      for pid in "${pids[@]}"; do
        svc="$(systemctl status "$pid" --no-pager 2>/dev/null | head -n 1 | awk '{print $2}' | sed 's/\.service$//')"
        if [[ -z "${svc}" ]]; then svc="$(ps -p "$pid" -o comm=)"; fi
        services+=("${svc}")
      done
      unique_services=$(printf "%s\n" "${services[@]}" | sort -u | paste -sd, -)
      for var in "${uos_server_ports_changeable[@]}"; do
        if [[ "${!var}" == "${port}" ]]; then
          new_port=$((port+1))
          while [[ -n "$(ss -ltn "( sport = :${new_port} )" | awk 'NR>1')" ]]; do
            new_port=$((new_port+1))
          done
          if [[ "${uos_server_ports_check_header_printed}" != 'true' ]]; then header; uos_server_ports_check_header_printed="true"; fi
          echo -e "${YELLOW}#${RESET} Port ${port} was in use by ${unique_services}, switching to port ${new_port}..."
          echo -e "$(date +%F-%T.%6N) | Port ${port} in use by ${unique_services}, attempting to change it to port ${new_port}" &>> "${eus_dir}/logs/uos-server-ports-check.log"
          # Update array + actual variable
          uos_server_ports_used["${uos_server_port}"]="${new_port}"
          if printf -v "${var}" '%s' "${new_port}"; then
            echo -e "$(date +%F-%T.%6N) | Successfully updated ${var} to port ${new_port}!" &>> "${eus_dir}/logs/uos-server-ports-check.log"
            echo -e "${GREEN}#${RESET} Successfully updated the variable to port ${new_port}! \\n"
            if [[ -n "${port_variable_install_flag[${var}]}" ]]; then
              uos_server_install_flags+=( "${port_variable_install_flag[$var]}" "${new_port}" )
            fi
            continue 2
          else
            echo -e "$(date +%F-%T.%6N) | Failed to update ${var} to port ${new_port}..." &>> "${eus_dir}/logs/uos-server-ports-check.log"
            echo -e "${RED}#${RESET} Failed to update the variable to port ${new_port}... \\n"
          fi
        fi
      done
      if [[ "${unique_services}" == "unifi" && "${uos_server_overlapping_ports_message_printed}" != 'true' ]]; then
        uos_server_overlapping_ports_message_printed="true"
        header_red
        echo -e "${YELLOW}#${RESET} The UniFi Network Application appears to be running already..."
        echo -e "${YELLOW}#${RESET} The UniFi OS Server software uses overlapping ports, which means that the"
        echo -e "${YELLOW}#${RESET} UniFi Network Application has to be stopped in order to proceed with the install\\n"
        while true; do
          if [[ "${script_option_skip}" != 'true' ]]; then read -rp $'\033[39m#\033[0m Do you want to proceed with the UniFi OS Server install? (y/N) ' yes_no; fi
          case "$yes_no" in
            [Yy]*)
              echo -e "${GREEN}#${RESET} OK! Proceeding with the install of the UniFi OS Server software!\\n"
              sleep 2
              break;;
            [Nn]*|"") cancel_script; break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
          esac
        done
      fi
      if [[ "${uos_server_ports_check_header_printed}" != 'true' ]]; then header; uos_server_ports_check_header_printed="true"; fi
      echo -e "${YELLOW}#${RESET} Port ${port} is in use by: ${unique_services} (PIDs: ${pids[*]})..."
      echo -e "$(date +%F-%T.%6N) | Port ${port} is in use by: ${unique_services} (PIDs ${pids[*]})" &>> "${eus_dir}/logs/uos-server-ports-check.log"
      while true; do
        if [[ "${script_option_skip}" != 'true' ]]; then read -rp $'\033[39m#\033[0m Do you want to stop '"${unique_services}"'? (Y/n) ' yes_no; fi
        case "$yes_no" in
          [Yy]*|"")
            for idx in "${!pids[@]}"; do
              pid="${pids[$idx]}"
              svc="${services[$idx]}"
              # Try to detect if PID belongs to a real systemd unit
              unit="$(systemctl status "${pid}" --no-pager 2>/dev/null | awk '/Loaded:/ {print $2}' | sed -n 's/\.service$//p')"
              if [[ -n "${unit}" ]]; then
                echo -e "\\n${WHITE_R}#${RESET} Attempting to stop service unit ${unit}.service..."
                echo -e "$(date +%F-%T.%6N) | Attempting to stop service unit ${unit}.service..." &>> "${eus_dir}/logs/uos-server-ports-check.log"
                if systemctl stop "${unit}.service" &>> "${eus_dir}/logs/uos-server-ports-check.log"; then
                  echo -e "$(date +%F-%T.%6N) | Successfully stopped ${unit}.service!" &>> "${eus_dir}/logs/uos-server-ports-check.log"
                  echo -e "${GREEN}#${RESET} Successfully stopped ${unit}.service!\\n"
                else
                  echo -e "$(date +%F-%T.%6N) | Failed to stop ${unit}.service (PID ${pid})" &>> "${eus_dir}/logs/uos-server-ports-check.log"
                  abort_reason="Failed to stop ${unit}.service (PID ${pid}) during the UniFi OS Server ports check process"
                  abort
                fi
              elif [[ -n "${svc}" ]]; then
                echo -e "\n${WHITE_R}#${RESET} Attempting to stop service ${svc}.service..."
               if systemctl stop "${svc}.service" &>> "${eus_dir}/logs/uos-server-ports-check.log"; then
                  echo -e "${GREEN}#${RESET} Successfully stopped ${svc}.service!\\n"
                else
                  echo -e "\n${WHITE_R}#${RESET} Attempting to kill PID ${pid} (${svc})..."
                  if kill "$pid" &>> "${eus_dir}/logs/uos-server-ports-check.log"; then
                    echo -e "${GREEN}#${RESET} Successfully killed PID ${pid}!\\n"
                  else
                    abort_reason="Failed to kill PID ${pid} (${svc}) during the UniFi OS Server ports check process"
                    abort
                  fi
                fi
              else
                echo -e "$(date +%F-%T.%6N) | Attempting to kill PID ${pid} (${svc})..." &>> "${eus_dir}/logs/uos-server-ports-check.log"
                echo -e "\\n${WHITE_R}#${RESET} Attempting to kill PID ${pid} (${svc})..."
                if kill "$pid" &>> "${eus_dir}/logs/uos-server-ports-check.log"; then
                  echo -e "$(date +%F-%T.%6N) | Successfully killed PID ${pid}!" &>> "${eus_dir}/logs/uos-server-ports-check.log"
                  echo -e "${GREEN}#${RESET} Successfully killed PID ${pid}!\\n"
                else
                  echo -e "$(date +%F-%T.%6N) | Failed to kill PID ${pid} (${svc})..." &>> "${eus_dir}/logs/uos-server-ports-check.log"
                  abort_reason="Failed to kill PID ${pid} (${svc}) during the UniFi OS Server ports check process"
                  abort
                fi
              fi
            done
            break;;
          [Nn]*) abort_reason="Ports required by UniFi OS Server are already in use (services: ${unique_services})."; abort;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    else
      echo -e "$(date +%F-%T.%6N) | Port ${port} is free" &>> "${eus_dir}/logs/uos-server-ports-check.log"
    fi
  done
  if [[ "${uos_server_ports_check_header_printed}" == 'true' ]]; then sleep 3; fi
}

cleanup_codename_mismatch_repos() {
  get_distro
  if [[ -n "$(command -v jq)" ]]; then
    list_of_distro_versions="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/list-versions?list-all" 2> /dev/null | jq -r '.[]' 2> /dev/null)"
  else
    list_of_distro_versions="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/list-versions?list-all" 2> /dev/null | sed -e 's/\[//g' -e 's/\]//g' -e 's/ //g' -e 's/,//g' | grep .)"
  fi
  found_codenames=()
  if [[ -f "/etc/apt/sources.list.d/glennr-install-script.list" ]]; then
    while IFS= read -r line; do
      while read -r codename; do
        if [[ "$line" == *"$codename"* && "$codename" != "$os_codename" ]]; then
          found_codenames+=("$codename")
        fi
      done <<< "${list_of_distro_versions}"
    done < <(grep -v '^[[:space:]]*$' "/etc/apt/sources.list.d/glennr-install-script.list")
    IFS=$'\n' read -r -d '' -a unique_found_codenames < <(printf "%s\n" "${found_codenames[@]}" | sort -u && printf '\0')
    if [[ "${#unique_found_codenames[@]}" -gt "0" ]]; then
      for codename in "${unique_found_codenames[@]}"; do
        sed -i "/$codename/d" "/etc/apt/sources.list.d/glennr-install-script.list" >/dev/null 2>&1
      done
    fi
  fi
  if [[ -f "/etc/apt/sources.list.d/glennr-install-script.sources" ]]; then
    while IFS= read -r line; do
      while read -r codename; do
        if [[ "$line" == *"$codename"* && "$codename" != "$os_codename" ]]; then
          found_codenames+=("$codename")
        fi
      done <<< "${list_of_distro_versions}"
    done < <(grep -v '^[[:space:]]*$' "/etc/apt/sources.list.d/glennr-install-script.sources")
    IFS=$'\n' read -r -d '' -a unique_found_codenames < <(printf "%s\n" "${found_codenames[@]}" | sort -u && printf '\0')
    if [[ "${#unique_found_codenames[@]}" -gt "0" ]]; then
      for codename in "${unique_found_codenames[@]}"; do
        entry_block_start_line="$(awk '!/^#/ && /Types:/ { types_line=NR } /'"${codename}"'/ && !/^#/ && !seen[types_line]++ { print types_line }' "/etc/apt/sources.list.d/glennr-install-script.sources" | head -n1)"
        entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "/etc/apt/sources.list.d/glennr-install-script.sources")"
        sed -i "${entry_block_start_line},${entry_block_end_line}d" "/etc/apt/sources.list.d/glennr-install-script.sources" &>/dev/null
      done
    fi
  fi
}

cleanup_unifi_repos() {
  repo_file_patterns=( "ui.com\\/downloads" "ubnt.com\\/downloads" )
  while read -r repo_file; do
    for pattern in "${repo_file_patterns[@]}"; do
      sed -e "/${pattern}/ s/^#*/#/g" -i "${repo_file}"
    done
  done < <(find /etc/apt/ -type f -name "*.list" -exec grep -ilE 'ui.com|ubnt.com' {} +)
  # Handle .sources files if using DEB822 format
  while read -r sources_file; do
    for pattern in "${repo_file_patterns[@]}"; do
      entry_block_start_line="$(awk '!/^#/ && /Types:/ { types_line=NR } /'"${pattern}"'/ && !/^#/ && !seen[types_line]++ { print types_line }' "${sources_file}" | head -n1)"
      entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "${sources_file}")"
      sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${sources_file}" &>/dev/null
    done
  done < <(find /etc/apt/sources.list.d/ -type f -name "*.sources")
}
if [[ "$(find /etc/apt/ -type f \( -name "*.sources" -o -name "*.list" \) -exec grep -lE '^[^#]*\b(ui|ubnt)\.com' {} + | wc -l)" -gt "1" ]]; then cleanup_unifi_repos; fi

check_dns() {
  system_dns_servers="($(grep -s '^nameserver' /etc/resolv.conf /run/systemd/resolve/resolv.conf | awk '{print $2}'))"
  local domains=("mongodb.com" "repo.mongodb.org" "pgp.mongodb.com" "ubuntu.com" "ui.com" "ubnt.com" "glennr.nl" "raspbian.org" "adoptium.org")
  local target_domain="$1"
  if [[ -n "${target_domain}" ]]; then domains=("${target_domain}"); fi
  if command -v host &> /dev/null; then
    dns_check_command="host"
  elif command -v ping &> /dev/null; then
    dns_check_command="ping -c 1 -W2"
  else
    echo -e "$(date +%F-%T.%6N) | No DNS check command available (host or ping)..." &>> "${eus_dir}/logs/dns-check.log"
    return 1
  fi
  if [[ -n "${dns_check_command}" ]]; then
    for domain in "${domains[@]}"; do
      if ! ${dns_check_command} "${domain}" &> /dev/null; then
        echo -e "$(date +%F-%T.%6N) | Failed to resolve ${domain}..." &>> "${eus_dir}/logs/dns-check.log"
        local dns_servers=("1.1.1.1" "8.8.8.8")
        for dns_server in "${dns_servers[@]}"; do
          if ! grep -qF "${dns_server}" /etc/resolv.conf; then
            if echo "nameserver ${dns_server}" | tee -a /etc/resolv.conf >/dev/null; then
              echo -e "$(date +%F-%T.%6N) | Added ${dns_server} to /etc/resolv.conf..." &>> "${eus_dir}/logs/dns-check.log"
              if ${dns_check_command} "${domain}" &> /dev/null; then
                echo -e "$(date +%F-%T.%6N) | Successfully resolved ${domain} after adding ${dns_server}." &>> "${eus_dir}/logs/dns-check.log"
                return 0
              fi
            fi
          fi
        done
        return 1
      fi
    done
  fi
  return 0
}

check_for_block_page() {
  local code loc domain=""
  if command -v curl >/dev/null 2>&1; then
    read -r code loc < <(curl -ksS -o /dev/null --max-redirs 0 -w '%{http_code} %{redirect_url}\n' "https://api.glennr.nl/api/ssl-check")
  elif command -v wget >/dev/null 2>&1; then
    local headers
    headers="$(wget --no-check-certificate --max-redirect=0 --server-response -qO- "https://api.glennr.nl/api/ssl-check" 2>&1)"
    code="$(grep -m1 'HTTP/' <<< "$headers" | awk '{print $2}')"
    loc="$(grep -i '^  Location:' <<< "$headers" | head -n1 | awk '{print $2}' | tr -d '\r')"
  else
    echo -e "$(date +%F-%T.%6N) | Neither curl nor wget is available..." &>> "${eus_dir}/logs/block-page-check.log"
    return 1
  fi
  loc="${loc%$'\r'}"
  if [[ "${loc}" == http*://* ]]; then
    domain="${loc#*://}"
    domain="${domain%%/*}"
  fi
  if [[ "${code}" =~ ^30(1|2|7|8)$ && -n "${domain}" && ! "${domain}" =~ (^|\.)glennr\.nl$ ]]; then
    echo -e "$(date +%F-%T.%6N) | Traffic is being redirected/forwarded to \"${loc}\" with HTTP code ${code}..." &>> "${eus_dir}/logs/block-page-check.log"
    if [[ "${script_option_skip}" != "true" ]]; then
      header_red
      printf '%b#%b Your setup/firewall appears to be blocking or redirecting calls to "*.glennr.nl"...\n' "${RED}" "${RESET}"
      printf '%b#%b Traffic is being redirected/forwarded to the location below via HTTP code %s...\n' "${RED}" "${RESET}" "${code}"
      printf '%b#%b destination: %s\n\n' "${RED}" "${RESET}" "${loc}"
      read -rp '# Did you add "*.glennr.nl" to the allow/exclusion list? (Y/n) ' yes_no
      case "$yes_no" in
        [Nn]*) header_red; printf '# The script will continue, but you may experience unexpected results due to blocked calls...\n'; sleep 5;;
        *) return;;
      esac
      start_script_header
    fi
  fi
}

check_repository_key_permissions() {
  if [[ "$(stat -c %a "${repository_key_location}")" != "644" ]]; then
    if chmod 644 "${repository_key_location}" &>> "${eus_dir}/logs/update-repository-key-permissions.log"; then
      echo -e "$(date +%F-%T.%6N) | Successfully updated the permissions for ${repository_key_location} to 644!" &>> "${eus_dir}/logs/update-repository-key-permissions.log"
    else
      echo -e "$(date +%F-%T.%6N) | Failed to set the permissions for ${repository_key_location} to 644..." &>> "${eus_dir}/logs/update-repository-key-permissions.log"
    fi
  fi
  unset repository_key_location
}

check_apt_listbugs() {
  if "$(which dpkg)" -l apt-listbugs 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ -e "/etc/apt/apt.conf.d/10apt-listbugs" && "${apt_listbugs_deactivated}" != 'true' ]]; then
    IFS=$'\n' read -r -d '' -a lines < <(grep -n -v '^//' /etc/apt/apt.conf.d/10apt-listbugs | awk -F':' '{print $1}' && printf '\0')
    for line in "${lines[@]}"; do sed -i "${line}s/^/\/\/ EUS Disabled \/\/ /" /etc/apt/apt.conf.d/10apt-listbugs 2> /dev/null; done
    apt_listbugs_deactivated="true"
  elif [[ "${apt_listbugs_deactivated}" == 'true' ]]; then
    sed -i 's/^\/\/ EUS Disabled \/\/ //' /etc/apt/apt.conf.d/10apt-listbugs 2> /dev/null
  fi
}

validate_http_proxy() {
  local proxy="$1" host port
  if ! [[ "${proxy}" =~ ^(https?)://([^/@]+@)?(\[[0-9a-fA-F:]+\]|[^/:@]+)(:([0-9]+))?(/.*)?$ ]]; then
    echo -e "$(date +%F-%T.%6N) | Invalid proxy detected: ${proxy} (Incorrect format)" &>> "${eus_dir}/logs/http-proxy.log"; return 1
  fi
  host="${BASH_REMATCH[3]//[\[\]]/}"; port="${BASH_REMATCH[5]}"
  if ! [[ "${host}" =~ ^[0-9.]+$ || "${host}" == *:* ]]; then   # skip DNS check for IP literals
    if command -v getent >/dev/null 2>&1 && ! getent hosts "${host}" >/dev/null; then
      echo -e "$(date +%F-%T.%6N) | Invalid proxy detected: ${proxy} (Unresolvable hostname via getent)" &>> "${eus_dir}/logs/http-proxy.log"; return 1
    fi
  fi
  if [[ -n "${port}" ]] && ! (echo > "/dev/tcp/${host}/${port}") 2>/dev/null; then
    echo -e "$(date +%F-%T.%6N) | Invalid proxy detected: ${proxy} (Port unreachable)" &>> "${eus_dir}/logs/http-proxy.log"; return 1
  fi
  return 0
}

locate_http_proxy() {
  env_proxies="$(grep -sE '^[^#]*http_proxy|^[^#]*https_proxy' '/etc/environment' 2> /dev/null | awk -F '=' '{print $2}' | tr -d '"')"
  profile_proxies="$(find /etc/profile.d/ -type f -exec sh -c 'grep -E "^[^#]*http_proxy|^[^#]*https_proxy" "$1" | awk -F "=" "{print \$2}" | tr -d "\""' _ {} \;)"
  apt_proxies="$(apt-config dump 2> /dev/null | grep -iE '^Acquire::(http|https)::Proxy(::[^ ]+)? ' | awk -F'"' '{print $2}' | grep -viE '^(DIRECT|)$')"
  wget_proxies="$(grep -sE '^[^#]*http_proxy|^[^#]*https_proxy' '/etc/wgetrc' 2> /dev/null | awk -F '=' '{print $2}' | tr -d '"')"
  http_proxy=""
  unset noproxy_curl_argument curl_proxy_arg
  if [[ -n "${env_proxies}" ]] || [[ -n "${profile_proxies}" ]] || [[ -n "${apt_proxies}" ]] || [[ -n "${wget_proxies}" ]]; then
    mapfile -t all_proxies < <(
      printf "%s\n" "${env_proxies}" "${profile_proxies}" "${apt_proxies}" "${wget_proxies}" |
      sed 's:/*$::' |
      sort -u |
      grep -v '^$'
    )
    valid_proxies=()
    for proxy in "${all_proxies[@]}"; do
      if validate_http_proxy "${proxy}"; then
        valid_proxies+=("${proxy}")
      fi
    done
    if ((${#valid_proxies[@]} > 0)); then
      http_proxy="${valid_proxies[$((${#valid_proxies[@]} - 1))]}"
    fi
    if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        json_proxies="$(printf '%s\n' "${valid_proxies[@]}" | jq -R -s 'split("\n") | map(select(length > 0))')"
        jq --argjson proxies "$json_proxies" '.database."http-proxy" = $proxies' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        json_proxies="$(printf '%s\n' "${valid_proxies[@]}" | awk '{ printf "\"%s\",\n", $0 }' | sed '$s/,$//' | sed -e '1s/^/[/' -e '$s/$/]/')"
        jq '.database["http-proxy"] = '"$json_proxies"'' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    if [[ -n "${http_proxy}" ]]; then noproxy_curl_argument=('--noproxy' '127.0.0.1,localhost'); fi
    if [[ -z "${env_proxies}" && -n "${http_proxy}" ]]; then curl_proxy_arg=('--proxy' "${http_proxy}"); fi
  fi
}

eus_database_move() {
  if [[ -z "${eus_database_move_file}" ]]; then eus_database_move_file="${eus_dir}/db/db.json"; eus_database_move_log_file="${eus_dir}/logs/eus-database-management.log"; fi
  if [[ -s "${eus_database_move_file}.tmp" ]] && jq . "${eus_database_move_file}.tmp" >/dev/null 2>&1; then
    mv "${eus_database_move_file}.tmp" "${eus_database_move_file}" &>> "${eus_database_move_log_file}"
  else
    if ! [[ -s "${eus_database_move_file}.tmp" ]]; then
      echo -e "$(date +%F-%T.%6N) | \"${eus_database_move_file}.tmp\" is empty." >> "${eus_database_move_log_file}"
    else
      echo -e "$(date +%F-%T.%6N) | \"${eus_database_move_file}.tmp\" does not contain valid JSON. Contents:" >> "${eus_database_move_log_file}"
      cat "${eus_database_move_file}.tmp" >> "${eus_database_move_log_file}"
    fi
  fi
  unset eus_database_move_file
}

set_curl_arguments() {
  eus_dir_value
  locate_http_proxy
  if [[ "$(command -v jq)" ]]; then ssl_check_status="$(curl "${curl_proxy_arg[@]}" --silent --max-time 10 "https://api.glennr.nl/api/ssl-check" 2> /dev/null | jq -r '.status' 2> /dev/null)"; else ssl_check_status="$(curl "${curl_proxy_arg[@]}" --silent --max-time 10 "https://api.glennr.nl/api/ssl-check" 2> /dev/null | grep -oP '(?<="status":")[^"]+')"; fi
  if [[ "${ssl_check_status}" != "OK" ]]; then
    if [[ -e "/etc/ssl/certs/" ]]; then
      if [[ "$(command -v jq)" ]]; then ssl_check_status="$(curl "${curl_proxy_arg[@]}" --silent --max-time 10 --capath /etc/ssl/certs/ "https://api.glennr.nl/api/ssl-check" 2> /dev/null | jq -r '.status' 2> /dev/null)"; else ssl_check_status="$(curl "${curl_proxy_arg[@]}" --silent --max-time 10 --capath /etc/ssl/certs/ "https://api.glennr.nl/api/ssl-check" 2> /dev/null | grep -oP '(?<="status":")[^"]+')"; fi
      if [[ "${ssl_check_status}" == "OK" ]]; then curl_args="--capath /etc/ssl/certs/"; fi
    fi
    if [[ -z "${curl_args}" && "${ssl_check_status}" != "OK" ]]; then
      # Only skip verification on certificate errors, not on timeouts or outages.
      curl "${curl_proxy_arg[@]}" --silent --output /dev/null --max-time 10 "https://api.glennr.nl/api/ssl-check" 2> /dev/null
      if [[ "$?" =~ ^(51|60|77)$ ]]; then curl_args="--insecure"; fi
    fi
  fi
  if [[ -z "${curl_args}" ]]; then curl_args="--silent"; elif [[ "${curl_args}" != *"--silent"* ]]; then curl_args+=" --silent"; fi
  if [[ -n "${curl_proxy_arg[*]}" ]]; then curl_args+=" ${curl_proxy_arg[*]}"; fi
  if [[ "${curl_args}" != *"--show-error"* ]]; then curl_args+=" --show-error"; fi
  if [[ "${curl_args}" != *"--retry"* ]]; then curl_args+=" --retry 3"; fi
  IFS=' ' read -r -a curl_argument <<< "${curl_args}"
  trimmed_args="${curl_args//--silent/}"
  trimmed_args="$(echo "$trimmed_args" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
  IFS=' ' read -r -a nos_curl_argument <<< "${trimmed_args}"
}
if [[ "$(command -v curl)" ]]; then set_curl_arguments; fi

check_unifi_folder_permissions() {
  eus_directory_location="/tmp/EUS"
  eus_create_directories "mongodb-upgrade-${mongodb_upgrade_date}"
  while read -r target; do
    echo -e "\\nPermissions for target: ${target}" &>> "/tmp/EUS/mongodb-upgrade-${mongodb_upgrade_date}/${check_unifi_folder_permissions_state}-folder-permisisons"
    ls -lL "${target}" &>> "/tmp/EUS/mongodb-upgrade-${mongodb_upgrade_date}/${check_unifi_folder_permissions_state}-folder-permisisons"
    if [[ -d "${target}" ]]; then
      ls -l "${target}"/* &>> "/tmp/EUS/mongodb-upgrade-${mongodb_upgrade_date}/${check_unifi_folder_permissions_state}-folder-permisisons"
    fi
  done < <(find "/usr/lib/unifi" -maxdepth 1)
}

check_docker_setup() {
  if [[ -f /.dockerenv ]] || grep -sq '/docker/' /proc/1/cgroup || { command -v pgrep &>/dev/null && (pgrep -f "^dockerd" &>/dev/null || pgrep -f "^containerd" &>/dev/null); }; then docker_setup="true"; else docker_setup="false"; fi
  if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '."database" += {"docker-container": "'"${docker_setup}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg docker_setup "$docker_setup" '.database = (.database + {"docker-container": $docker_setup})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}

check_lxc_setup() {
  if grep -sqE '(/lxc/|/lxd/)' /proc/1/cgroup 2>/dev/null || tr '\0' '\n' </proc/1/environ 2>/dev/null | grep -sqE '^container=(lxc|lxd)$'; then lxc_setup="true"; else lxc_setup="false"; fi
  if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '."database" += {"lxc-container": "'"${lxc_setup}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg lxc_setup "$lxc_setup" '.database = (.database + {"lxc-container": $lxc_setup})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}

check_wsl_setup() {
  if grep -qi microsoft /proc/version; then wsl_setup="true"; else wsl_setup="false"; fi
  if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '."database" += {"wsl-container": "'"${wsl_setup}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg wsl_setup "$wsl_setup" '.database = (.database + {"wsl-container": $wsl_setup})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}

update_eus_db() {
  if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
    if [[ -n "${script_local_version_dots}" ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '.scripts."'"${script_name}"'" |= if .["versions-ran"] | index("'"${script_local_version_dots}"'") | not then .["versions-ran"] += ["'"${script_local_version_dots}"'"] else . end' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg script_name "$script_name" --arg script_local_version_dots "$script_local_version_dots" '.scripts[$script_name] |= (if (.["versions-ran"] | map(select(. == $script_local_version_dots)) | length == 0) then .["versions-ran"] += [$script_local_version_dots] else . end)' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    if [[ -z "${abort_reason}" ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        script_success="$(jq -r '.scripts."'"${script_name}"'".success' "${eus_dir}/db/db.json")"
      else
        script_success="$(jq --arg script_name "$script_name"  -r '.scripts[$script_name]["success"]' "${eus_dir}/db/db.json")"
      fi
      ((script_success=script_success+1))
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --arg script_success "${script_success}" '."scripts"."'"${script_name}"'" += {"success": "'"${script_success}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg script_name "$script_name" --arg script_success "$script_success" '.scripts[$script_name] += {"success": $script_success}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    if [[ "${update_at_support_file}" != 'true' ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        script_total_runs="$(jq -r '.scripts."'"${script_name}"'"."total-runs"' "${eus_dir}/db/db.json")"
      else
        script_total_runs="$(jq --arg script_name "$script_name"  -r '.scripts[$script_name]["total-runs"]' "${eus_dir}/db/db.json")"
      fi
      ((script_total_runs=script_total_runs+1))
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --arg script_total_runs "${script_total_runs}" '."scripts"."'"${script_name}"'" += {"total-runs": "'"${script_total_runs}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg script_name "$script_name" --arg script_total_runs "$script_total_runs" '.scripts[$script_name] |= (. + {"total-runs": $script_total_runs})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    if [[ "${update_at_start_script}" == 'true' ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '."scripts"."'"${script_name}"'" += {"last-run": "'"$(date +%s)"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg script_name "$script_name" --arg last_run "$(date +%s)" '.scripts[$script_name] |= (. + {"last-run": $last_run})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
      unset update_at_start_script
    fi
    if [[ -n "${system_dns_servers}" ]]; then
      json_system_dns_servers="$(echo "$system_dns_servers" | sed 's/[()]//g' | tr ' ' '\n' | jq -R . | jq -s . | jq -c .)"
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --argjson dns "$json_system_dns_servers" '.database["name-servers"] = $dns' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq '.database["name-servers"] = '"$json_system_dns_servers"'' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    unset update_at_support_file
  fi
  check_docker_setup
  check_lxc_setup
  check_wsl_setup
  locate_http_proxy
}

get_timezone() {
  if command -v timedatectl >/dev/null 2>&1; then timezone="$(timedatectl | grep -i 'Time zone' | awk '{print $3}')"; if [[ -n "$timezone" ]]; then return; fi; fi
  if [[ -L /etc/localtime ]]; then timezone="$(readlink /etc/localtime | awk -F'/zoneinfo/' '{print $2}')"; if [[ -n "$timezone" ]]; then return; fi; fi
  if [[ -f /etc/timezone ]]; then timezone="$(cat /etc/timezone)"; if [[ -n "$timezone" ]]; then return; fi; fi
  timezone="$(date +"%Z")"; if [[ -n "$timezone" ]]; then return; fi
}

add_existing_path() {
  local path
  for path in "$@"; do
    [[ -e "${path}" ]] && archive_inputs+=("${path}")
  done
}

collect_uos_support_files() {
  local support_zip
  if command -v uosserver > /dev/null 2>&1; then
    local cmd=(uosserver support)
    command -v timeout > /dev/null 2>&1 && cmd=(timeout 300 "${cmd[@]}")
    while IFS= read -r support_zip; do
      [[ -n "${support_zip}" && -f "${support_zip}" ]] && archive_inputs+=("${support_zip}")
    done < <("${cmd[@]}" 2>/dev/null | grep -oE '/tmp/(unifi|uos)-[^ ]+\.zip')
  fi
}

register_support_file_in_db() {
  local register_support_file_name="$1"
  if [[ -f "${eus_dir}/db/db.json" && -n "$(command -v jq)" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '.scripts."'"${script_name}"'" |= . + {"support": ((.support // {}) + {("'"${register_support_file_name}"'"): {"abort-reason": "'"${abort_reason}"'","upload-results": ""}})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg script_name "$script_name" --arg support_file_name "$register_support_file_name" --arg abort_reason "$abort_reason" '.scripts[$script_name] |= (. + {support: ((.support // {}) + {($support_file_name): {"abort-reason": $abort_reason,"upload-results": ""}})})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}

set_support_file_upload_result_in_db() {
  local register_support_file_name="$1"
  local register_upload_result="$2"
  if [[ -f "${eus_dir}/db/db.json" && -n "$(command -v jq)" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '.scripts."'"${script_name}"'".support."'"${register_support_file_name}"'"."upload-results" = "'"${register_upload_result}"'"' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg script_name "$script_name" --arg support_file_name "$register_support_file_name" --arg upload_result "$register_upload_result" '.scripts[$script_name].support[$support_file_name]["upload-results"] = $upload_result' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}

select_support_archive_type() {
  support_archive_type=""
  if dpkg -l xz-utils 2> /dev/null | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    support_archive_type="tar.xz"
  elif dpkg -l zstd 2> /dev/null | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    support_archive_type="tar.zst"
  elif dpkg -l tar 2> /dev/null | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    support_archive_type="tar.gz"
  elif dpkg -l zip 2> /dev/null | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    support_archive_type="zip"
  fi
  [[ -n "${support_archive_type}" ]]
}

build_support_archive_inputs() {
  archive_inputs=()
  add_existing_path \
    "/tmp/EUS" \
    "${eus_dir}" \
    "/usr/lib/unifi/logs" \
    "/etc/apt/sources.list" \
    "/etc/apt/sources.list.d/" \
    "/etc/apt/preferences" \
    "/etc/apt/keyrings" \
    "/etc/apt/trusted.gpg.d/" \
    "/etc/apt/preferences.d/" \
    "/etc/default/unifi" \
    "/etc/environment" \
    "/etc/systemd/system/unifi.service.d/" \
    "/lib/systemd/system/unifi.service" \
    "/var/lib/apt/" \
    "/usr/lib/unifi/data/db/version" \
    "/var/lib/uosserver/"
  local dpkg_log
  for dpkg_log in /var/log/dpkg.log*; do
    [[ -e "${dpkg_log}" ]] && archive_inputs+=("${dpkg_log}")
  done
  collect_uos_support_files
}

create_support_archive() {
  local archive_target="$1"
  local -a tar_cmd=()
  local -a tar_excludes=(
    "--exclude=${eus_dir}/go.tar.gz"
    "--exclude=${eus_dir}/unifi_db"
    "--exclude=${eus_dir}/tmp"
    "--exclude=/usr/lib/unifi/logs/remote"
  )
  case "${support_archive_type}" in
    tar.xz)
      tar_cmd=(tar cJf "${archive_target}")
      "${tar_cmd[@]}" "${tar_excludes[@]}" "${archive_inputs[@]}" &> /dev/null
      ;;
    tar.zst)
      tar_cmd=(tar --use-compress-program=zstd -cf "${archive_target}")
      "${tar_cmd[@]}" "${tar_excludes[@]}" "${archive_inputs[@]}" &> /dev/null
      ;;
    tar.gz)
      tar_cmd=(tar czf "${archive_target}")
      "${tar_cmd[@]}" "${tar_excludes[@]}" "${archive_inputs[@]}" &> /dev/null
      ;;
    zip)
      zip -r "${archive_target}" "${archive_inputs[@]}" \
        -x "${eus_dir}/go.tar.gz" \
        -x "${eus_dir}/unifi_db/*" \
        -x "${eus_dir}/tmp/*" \
        -x "/usr/lib/unifi/logs/remote/*" &> /dev/null
      ;;
    *)
      return 1
      ;;
  esac
}

create_additional_data_archive() {
  local archive_target="$1"
  shift
  local -a tar_cmd=()
  case "${support_archive_type}" in
    tar.xz)
      tar_cmd=(tar cJf "${archive_target}")
      "${tar_cmd[@]}" "$@" &> /dev/null
      ;;
    tar.zst)
      tar_cmd=(tar --use-compress-program=zstd -cf "${archive_target}")
      "${tar_cmd[@]}" "$@" &> /dev/null
      ;;
    tar.gz)
      tar_cmd=(tar czf "${archive_target}")
      "${tar_cmd[@]}" "$@" &> /dev/null
      ;;
    zip)
      zip -r "${archive_target}" "$@" &> /dev/null
      ;;
    *)
      return 1
      ;;
  esac
}

support_file() {
  local support_dir="/tmp/EUS/support"
  local system_properties_file
  local system_properties_files
  local ood_dir
  local system_hostname=""
  local system_kernel_name=""
  local system_kernel_release=""
  local system_kernel_version=""
  local system_machine=""
  local system_hardware=""
  local system_os=""
  local system_runlevel=""
  local process_with_pid_1=""
  local cpu_cores=""
  local cpu_usage=""
  local cpu_architecture=""
  local cpu_type=""
  local mem_total=""
  local mem_free=""
  local mem_available=""
  local mem_used=""
  local mem_used_percentage=""
  local mem_buffers=""
  local mem_cached=""
  local mem_active=""
  local mem_inactive=""
  local mem_dirty=""
  local swap_total=""
  local swap_free=""
  local swap_used=""
  local swap_cached=""
  local support_file_uuid=""
  local support_archive_type=""
  local support_file=""
  local support_file_name=""
  local support_file_time=""
  local additional_support_file=""
  local additional_support_file_name=""
  local upload_result=""
  local yes_no=""
  local ubk_file=""
  local dir=""
  local ubk_files=()
  local -a archive_inputs=()
  if [[ "${update_at_support_file}" != 'true' ]]; then
    update_at_support_file="true"
    update_eus_db
  fi
  get_timezone
  if [[ "${set_lc_all}" == 'true' ]]; then
    if [[ -n "${original_lang}" ]]; then export LANG="${original_lang}"; else unset LANG; fi
    if [[ -n "${original_lcall}" ]]; then export LC_ALL="${original_lcall}"; else unset LC_ALL; fi
  fi
  if [[ "${script_option_support_file}" == 'true' ]]; then
    header
    abort_reason="Support File script option was issued"
  fi
  echo -e "${GRAY_R}#${RESET} Creating support file..."
  eus_directory_location="/tmp/EUS"
  eus_create_directories "support"
  if dpkg -l lsb-release 2> /dev/null | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    lsb_release -a &> "${support_dir}/lsb-release"
  else
    cat /etc/os-release &> "${support_dir}/os-release"
  fi
  if [[ -n "$(command -v jq)" && "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    df -hP | awk 'BEGIN {print"{\"disk-usage\":["}{if($1=="Filesystem")next;if(a)print",";print"{\"mount\":\""$6"\",\"size\":\""$2"\",\"used\":\""$3"\",\"avail\":\""$4"\",\"use%\":\""$5"\"}";a++;}END{print"]}";}' | jq &> "${support_dir}/disk-usage.json"
  else
    df -h &> "${support_dir}/df"
  fi
  uname -a &> "${support_dir}/uname-results"
  {
    echo -e "-----( lscpu )----- \n"; lscpu 2> /dev/null
    echo -e "-----( /proc/cpuinfo )----- \n"; cat /proc/cpuinfo 2> /dev/null
  } >> "${support_dir}/cpu-details.log"
  dmesg &> "${support_dir}/dmesg.log"
  {
    echo -e "-----( locale )----- \n"; locale 2> /dev/null
    echo -e "-----( locale --all-locales )----- \n"; locale --all-locales 2> /dev/null
    echo -e "-----( cat /etc/default/locale )----- \n"; cat /etc/default/locale 2> /dev/null
    echo -e "-----( cat /etc/locale.gen )----- \n"; cat /etc/locale.gen 2> /dev/null
    echo -e "-----( cat /etc/locale.alias )----- \n"; cat /etc/locale.alias 2> /dev/null
  } >> "${support_dir}/locale-results.log"
  {
    echo -e "-----( env )----- \n"; env 2> /dev/null
    echo -e "-----( cat /etc/environment )----- \n"; cat /etc/environment 2> /dev/null
  } >> "${support_dir}/environment-results.log"
  {
    echo -e "-----( --get-selections )----- \n"; update-alternatives --get-selections 2> /dev/null
    echo -e "-----( --display java )----- \n"; update-alternatives --display java 2> /dev/null
    echo -e "-----( JAVA_HOME results )----- \n"; grep -r 'JAVA_HOME' /etc/ 2> /dev/null
    echo -e "-----( readlink java )----- \n"; readlink -f /usr/bin/java 2> /dev/null
  } >> "${support_dir}/java-details.log"
  grep -is '^unifi:' /etc/passwd /etc/group &> "${support_dir}/unifi-user-group-results"
  while IFS= read -r -d '' system_properties_file; do
    {
      printf '\n------[ %s ]------\n\n' "${system_properties_file}"
      cat "${system_properties_file}"
      printf '\n'
    }
  done < <(find /usr/sbin -name "unifi*" -type f -print0) &> "${support_dir}/unifi-helper-results"
  ps -p $$ -o command= &> "${support_dir}/script-usage"
  echo "$PATH" &> "${support_dir}/PATH"
  cp "${script_location}" "${support_dir}/${script_file_name}" &> /dev/null
  dpkg -l | grep -E "mongo|oracle|openjdk|unifi|temurin" &> "${support_dir}/unifi-packages-list"
  dpkg -l &> "${support_dir}/dpkg-packages-list"
  journalctl -u unifi -p debug --since "1 week ago" --no-pager &> "${support_dir}/ujournal.log"
  journalctl --since yesterday --no-pager &> "${support_dir}/journal.log"
  [[ -e "${support_dir}/no-disk-space-info" ]] && rm --force "${support_dir}/no-disk-space-info" &> /dev/null
  # --- UniFi OS Server details ---
  if [[ -f /etc/systemd/system/uosserver.service || -f /etc/systemd/system/uosserver-updater.service ]]; then
    {
      if [[ -f /etc/systemd/system/uosserver.service ]]; then
        echo -e "-----( cat /etc/systemd/system/uosserver.service )----- \n"
        cat /etc/systemd/system/uosserver.service
      fi
      if [[ -f /etc/systemd/system/uosserver-updater.service ]]; then
        echo -e "\n-----( cat /etc/systemd/system/uosserver-updater.service )----- \n"
        cat /etc/systemd/system/uosserver-updater.service
      fi
      if systemctl list-unit-files uosserver.service &> /dev/null; then
        echo -e "\n-----( systemctl status uosserver --no-pager -l )----- \n"
        systemctl status uosserver --no-pager -l
      fi
      if systemctl list-unit-files uosserver-updater.service &> /dev/null; then
        echo -e "\n-----( systemctl status uosserver-updater --no-pager -l )----- \n"
        systemctl status uosserver-updater --no-pager -l
      fi
      if command -v journalctl > /dev/null 2>&1; then
        echo -e "\n-----( journalctl -u uosserver --no-pager -n 500 )----- \n"
        journalctl -u uosserver --no-pager -n 500
        echo -e "\n-----( journalctl -u uosserver-updater --no-pager -n 500 )----- \n"
        journalctl -u uosserver-updater --no-pager -n 500
      fi
    } &>> "${support_dir}/uosserver-details"
  fi
  {
    echo -e "-----( sysctl kernel.apparmor_restrict_unprivileged_userns user.max_user_namespaces )----- \n"
    sysctl kernel.apparmor_restrict_unprivileged_userns user.max_user_namespaces 2>&1
    echo -e "\n-----( systemctl status apparmor --no-pager -l )----- \n"
    systemctl status apparmor --no-pager -l 2>&1
    echo -e "\n-----( AppArmor profile files: unprivileged_userns / podman )----- \n"
    for apparmor_profile in /etc/apparmor.d/unprivileged_userns /etc/apparmor.d/podman; do
      if [[ -e "${apparmor_profile}" ]]; then ls -l "${apparmor_profile}"; else echo "${apparmor_profile} is missing"; fi
    done
    if command -v aa-status > /dev/null 2>&1; then echo -e "\n-----( aa-status )----- \n"; aa-status 2>&1; fi
    echo -e "\n-----( dmesg | grep -iE 'apparmor.*DENIED' | tail -n 50 )----- \n"
    dmesg 2>&1 | grep -iE 'apparmor.*DENIED' | tail -n 50
  } &> "${support_dir}/apparmor-details"
  {
    echo -e "-----( ls -lR /etc/containers )----- \n"
    if [[ -d /etc/containers ]]; then ls -lR /etc/containers 2>&1; else echo "/etc/containers is missing"; fi
    echo -e "\n-----( dpkg -S /etc/containers/policy.json )----- \n"
    dpkg -S /etc/containers/policy.json 2>&1
    echo -e "\n-----( dpkg-query conffiles: containers packages )----- \n"
    dpkg-query -W -f='${Package}: ${Conffiles}\n' golang-github-containers-common golang-github-containers-image containers-common podman 2>&1
    echo -e "\n-----( podman --version )----- \n"
    podman --version 2>&1
  } &> "${support_dir}/containers-details"
  while read -r ood_dir; do
    {
      echo -e "-----( du -sh ${ood_dir} )----- \n" &>> "${support_dir}/no-disk-space-info"
      du -sh "${ood_dir}"
      echo -e "-----( df -h ${ood_dir} )----- \n" &>> "${support_dir}/no-disk-space-info"
      df -h "${ood_dir}"
      echo -e "-----( df -hi ${ood_dir} )----- \n" &>> "${support_dir}/no-disk-space-info"
      df -hi "${ood_dir}"
    } &>> "${support_dir}/no-disk-space-info"
  done < <(grep -i "no space left on device" "${eus_dir}"/logs/* 2> /dev/null | grep -oP '(?<=to )/[^: ]+' | sort -u)
  if command -v timedatectl > /dev/null 2>&1; then
    {
      echo -e "-----( timedatectl )----- \n"
      if timedatectl --help | grep -ioq "\--all" 2> /dev/null; then timedatectl --all --no-pager 2> /dev/null; else timedatectl --no-pager 2> /dev/null; fi
      if timedatectl --help | grep -ioq "show-timesync" 2> /dev/null; then echo -e "\n-----( timedatectl show-timesync )----- \n"; timedatectl show-timesync --no-pager 2> /dev/null; fi
      if timedatectl --help | grep -ioq "timesync-status" 2> /dev/null; then echo -e "\n-----( timedatectl timesync-status )----- \n"; timedatectl timesync-status --no-pager 2> /dev/null; fi
    } >> "${support_dir}/timedatectl"
  fi
  ps axjf &> "${support_dir}/process-tree"
  if command -v netstat > /dev/null 2>&1; then netstat -tulp &> "${support_dir}/netstat-results.log"; fi
  if command -v ss > /dev/null 2>&1; then ss -ltnp &> "${support_dir}/ss-results.log"; fi
  {
    echo -e "-----( Is systemd PID 1? )----- \n"; ps -p1 -o comm= 2> /dev/null
    echo -e "-----( Can we talk to systemd? )----- \n"; systemctl is-system-running 2> /dev/null
    echo -e "-----( Is logind up? )----- \n"; systemctl status systemd-logind 2> /dev/null
    echo -e "-----( Does loginctl work at all? )----- \n"; loginctl seat-status 2>/dev/null || loginctl 2>/dev/null || echo "loginctl not working" 2> /dev/null
    echo -e "-----( Is dbus running? )----- \n"; systemctl status dbus --no-pager 2>/dev/null || pgrep -x dbus-daemon >/dev/null
  } >> "${support_dir}/systemd-status.log"
  lsblk -iJ -fs &> "${support_dir}/disk-layout.json"
  if command -v jq > /dev/null 2>&1; then
    system_hostname="$(uname --nodename)"
    system_kernel_name="$(uname --kernel-name)"
    system_kernel_release="$(uname --kernel-release)"
    system_kernel_version="$(uname --kernel-version)"
    system_machine="$(uname --machine)"
    system_hardware="$(uname --hardware-platform)"
    system_os="$(uname --operating-system)"
    if command -v runlevel > /dev/null 2>&1; then system_runlevel="$(runlevel | awk '{print $2}')"; else system_runlevel="command not found"; fi
    process_with_pid_1="$(ps -p 1 -o comm=)"
    cpu_cores="$(grep -ic processor /proc/cpuinfo)"
    cpu_usage="$(awk '{u=$2+$4; t=$2+$4+$5; if (NR==1){u1=u; t1=t;} else print ($2+$4-u1) * 100 / (t-t1) "%"; }' <(grep 'cpu ' /proc/stat) <(sleep 1;grep 'cpu ' /proc/stat))"
    cpu_architecture="$(dpkg --print-architecture)"
    cpu_type="$(uname -p)"
    mem_total="$(grep "^MemTotal:" /proc/meminfo | awk '{print $2}')"
    mem_free="$(grep "^MemFree:" /proc/meminfo | awk '{print $2}')"
    mem_available="$(grep "^MemAvailable:" /proc/meminfo | awk '{print $2}')"
    mem_used="$(($(grep "^MemTotal:" /proc/meminfo | awk '{print $2}') - $(grep "MemAvailable" /proc/meminfo | awk '{print $2}')))"
    mem_used_percentage="$(awk "BEGIN {printf \"%.2f\", ((${mem_total} - ${mem_available}) / ${mem_total}) * 100}")"
    mem_buffers="$(grep "^Buffers:" /proc/meminfo | awk '{print $2}')"
    mem_cached="$(grep "^Cached:" /proc/meminfo | awk '{print $2}')"
    mem_active="$(grep "^Active:" /proc/meminfo | awk '{print $2}')"
    mem_inactive="$(grep "^Inactive:" /proc/meminfo | awk '{print $2}')"
    mem_dirty="$(grep "^Dirty:" /proc/meminfo | awk '{print $2}')"
    swap_total="$(grep "^SwapTotal:" /proc/meminfo | awk '{print $2}')"
    swap_free="$(grep "^SwapFree:" /proc/meminfo | awk '{print $2}')"
    swap_used="$(($(grep "^SwapTotal:" /proc/meminfo | awk '{print $2}') - $(grep "SwapFree" /proc/meminfo | awk '{print $2}')))"
    swap_cached="$(grep "^SwapCached:" /proc/meminfo | awk '{print $2}')"
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq -n \
        --argjson "system-stats" "$(
          jq -n \
            --argjson "system" "$(
              jq -n \
                --arg system_hostname "${system_hostname}" \
                --arg system_kernel_name "${system_kernel_name}" \
                --arg system_kernel_release "${system_kernel_release}" \
                --arg system_kernel_version "${system_kernel_version}" \
                --arg system_machine "${system_machine}" \
                --arg system_hardware "${system_hardware}" \
                --arg system_os "${system_os}" \
                --arg timezone "${timezone}" \
                --arg system_runlevel "${system_runlevel}" \
                --arg process_with_pid_1 "${process_with_pid_1}" \
                "{ \"hostname\" : \"$system_hostname\", \"kernel-name\" : \"$system_kernel_name\", \"kernel-release\" : \"$system_kernel_release\", \"kernel-version\" : \"$system_kernel_version\", \"machine\" : \"$system_machine\", \"hardware\" : \"$system_hardware\", \"operating-system\" : \"$system_os\", \"timezone\" : \"$timezone\", \"runlevel\" : \"$system_runlevel\", \"init\" : \"$process_with_pid_1\" }" \
                '$ARGS.named'
            )" \
            '$ARGS.named' \
          jq -n \
            --argjson "cpu" "$(
              jq -n \
                --arg cpu_usage "${cpu_usage}" \
                --arg cpu_cores "${cpu_cores}" \
                --arg cpu_architecture "${cpu_architecture}" \
                --arg cpu_type "${cpu_type}" \
                "{ \"usage\" : \"$cpu_usage\", \"cores\" : \"$cpu_cores\", \"architecture\" : \"$cpu_architecture\", \"type\" : \"$cpu_type\" }" \
                '$ARGS.named'
            )" \
            '$ARGS.named' \
          jq -n \
            --argjson "memory" "$(
              jq -n \
                --arg mem_total "${mem_total}" \
                --arg mem_free "${mem_free}" \
                --arg mem_available "${mem_available}" \
                --arg mem_used "${mem_used}" \
                --arg mem_used_percentage "${mem_used_percentage}" \
                --arg mem_buffers "${mem_buffers}" \
                --arg mem_cached "${mem_cached}" \
                --arg mem_active "${mem_active}" \
                --arg mem_inactive "${mem_inactive}" \
                --arg mem_dirty "${mem_dirty}" \
                "{ \"total\" : \"$mem_total\", \"free\" : \"$mem_free\", \"available\" : \"$mem_available\", \"used\" : \"$mem_used\", \"used_percentage\" : \"$mem_used_percentage\", \"buffers\" : \"$mem_buffers\", \"cached\" : \"$mem_cached\", \"active\" : \"$mem_active\", \"inactive\" : \"$mem_inactive\", \"dirty\" : \"$mem_dirty\" }" \
                '$ARGS.named'
            )" \
            '$ARGS.named' \
          jq -n \
            --argjson "swap" "$(
              jq -n \
                --arg swap_total "${swap_total}" \
                --arg swap_free "${swap_free}" \
                --arg swap_used "${swap_used}" \
                --arg swap_cached "${swap_cached}" \
                "{ \"total\" : \"$swap_total\", \"free\" : \"$swap_free\", \"used\" : \"$swap_used\", \"cached\" : \"$swap_cached\" }" \
                '$ARGS.named'
            )" \
            '$ARGS.named'
        )" \
        '$ARGS.named' &> "${support_dir}/sysstat.json"
    else
      jq -n \
        --arg system_hostname "${system_hostname}" \
        --arg system_kernel_name "${system_kernel_name}" \
        --arg system_kernel_release "${system_kernel_release}" \
        --arg system_kernel_version "${system_kernel_version}" \
        --arg system_machine "${system_machine}" \
        --arg system_hardware "${system_hardware}" \
        --arg system_os "${system_os}" \
        --arg timezone "${timezone}" \
        --arg system_runlevel "${system_runlevel}" \
        --arg process_with_pid_1 "${process_with_pid_1}" \
        --arg cpu_usage "${cpu_usage}" \
        --arg cpu_cores "${cpu_cores}" \
        --arg cpu_architecture "${cpu_architecture}" \
        --arg cpu_type "${cpu_type}" \
        --arg mem_total "${mem_total}" \
        --arg mem_free "${mem_free}" \
        --arg mem_available "${mem_available}" \
        --arg mem_used "${mem_used}" \
        --arg mem_used_percentage "${mem_used_percentage}" \
        --arg mem_buffers "${mem_buffers}" \
        --arg mem_cached "${mem_cached}" \
        --arg mem_active "${mem_active}" \
        --arg mem_inactive "${mem_inactive}" \
        --arg mem_dirty "${mem_dirty}" \
        --arg swap_total "${swap_total}" \
        --arg swap_free "${swap_free}" \
        --arg swap_used "${swap_used}" \
        --arg swap_cached "${swap_cached}" \
        '{
          system: {
            hostname: $system_hostname,
            "kernel-name": $system_kernel_name,
            "kernel-release": $system_kernel_release,
            "kernel-version": $system_kernel_version,
            machine: $system_machine,
            hardware: $system_hardware,
            "operating-system": $system_os,
            "timezone": $timezone,
            runlevel: $system_runlevel,
            init: $process_with_pid_1
          },
          cpu: {
            usage: $cpu_usage,
            cores: $cpu_cores,
            architecture: $cpu_architecture,
            type: $cpu_type
          },
          memory: {
            total: $mem_total,
            free: $mem_free,
            available: $mem_available,
            used: $mem_used,
            "used-percentage": $mem_used_percentage,
            buffers: $mem_buffers,
            cached: $mem_cached,
            active: $mem_active,
            inactive: $mem_inactive,
            dirty: $mem_dirty
          },
          swap: {
            total: $swap_total,
            free: $swap_free,
            used: $swap_used,
            cached: $swap_cached
          }
        }' &> "${support_dir}/sysstat.json"
    fi
  fi
  if [[ -e "${eus_dir}" || -e "${unifi_db_eus_dir}" ]]; then
    find "${eus_dir}" "${unifi_db_eus_dir}" -type d -print -o -type f -print &> "${support_dir}/dirs_and_files"
  fi
  if [[ -d "/usr/lib/unifi/data/" ]]; then
    while read -r system_properties_files; do
      {
        echo -e "\n-----( ${system_properties_files} )----- \n"
        cat "${system_properties_files}"
      } >> "${support_dir}/unifi.system.properties"
    done < <(find /usr/lib/unifi/data/ -name "system.properties*" -type f)
    if grep -sqE 'mongo\.password|mongo\.uri' "${support_dir}/unifi.system.properties"; then
      sed -i -e '/mongo.password/d' -e '/mongo.uri/d' "${support_dir}/unifi.system.properties"
      echo "# Removed mongo.password and mongo.uri for privacy reasons" >> "${support_dir}/unifi.system.properties"
    fi
  fi
  if [[ "${unifi_core_system}" != 'true' && -n "$(apt-cache search debsums | awk '/debsums/{print$1}')" ]]; then
    if ! command -v debsums > /dev/null 2>&1; then
      "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install debsums &>> "${eus_dir}/logs/apt.log"
    fi
    if command -v debsums > /dev/null 2>&1; then
      debsums -c &> "${support_dir}/debsums-check-results"
    fi
  fi
  support_file_time="$(date +%Y%m%d-%H%M-%S%N)"
  if [[ -n "$(command -v jq)" && -f "${eus_dir}/db/db.json" ]]; then
    support_file_uuid="$(jq -r '.database.uuid' "${eus_dir}/db/db.json")-"
  fi
  build_support_archive_inputs
  if select_support_archive_type; then
    case "${support_archive_type}" in
      tar.xz) support_file="/tmp/eus-support-${support_file_uuid}${support_file_time}.tar.xz" ;;
      tar.zst) support_file="/tmp/eus-support-${support_file_uuid}${support_file_time}.tar.zst" ;;
      tar.gz) support_file="/tmp/eus-support-${support_file_uuid}${support_file_time}.tar.gz" ;;
      zip) support_file="/tmp/eus-support-${support_file_uuid}${support_file_time}.zip" ;;
    esac
    support_file_name="$(basename "${support_file}")"
    register_support_file_in_db "${support_file_name}"
    if ! create_support_archive "${support_file}"; then
      support_file=""
    fi
  fi
  if [[ -n "${support_file}" ]]; then
    echo -e "${GRAY_R}#${RESET} Support file has been created here: ${support_file} \\n"
    if [[ -n "$(command -v jq)" && -f "${eus_dir}/db/db.json" ]]; then
      if [[ "$(jq -r '.database["support-file-upload"]' "${eus_dir}/db/db.json")" != 'true' ]]; then
        read -rp $'\033[39m#\033[0m Do you want to upload the support file so that Glenn R. can review it and improve the script? (Y/n) ' yes_no
        case "$yes_no" in
          [Nn]*) ;;
          *) eus_support_one_time_upload="true" ;;
        esac
      fi
      if [[ "$(jq -r '.database["support-file-upload"]' "${eus_dir}/db/db.json")" == 'true' ]] || [[ "${eus_support_one_time_upload}" == 'true' ]]; then
        upload_result="$(curl "${curl_argument[@]}" -X POST -F "file=@${support_file}" "https://api.glennr.nl/api/eus-support" 2> /dev/null | jq -r '.[]' 2> /dev/null)"
        set_support_file_upload_result_in_db "${support_file_name}" "${upload_result}"
        if grep -sqE -m 1 "Error while running DB migration" "/usr/lib/unifi/logs/server.log"; then
          while read -r dir; do
            ubk_file="$(find "$dir" -type f -name "*.unf" -printf "%T@ %p\n" 2> /dev/null | sort -nr | head -n 1 | awk '{print $2}')"
            if [[ -f "${ubk_file}" ]]; then
              ubk_files+=("${ubk_file}")
            fi
          done < <(find "$(readlink -f /usr/lib/unifi/data)" -type d -name "*backup*" 2> /dev/null)
          if (( "${#ubk_files[@]}" )); then
            additional_support_file="/tmp/additional-data-${support_file_name}"
            additional_support_file_name="$(basename "${additional_support_file}")"
            if create_additional_data_archive "${additional_support_file}" "${ubk_files[@]}"; then
              register_support_file_in_db "${additional_support_file_name}"
              upload_result="$(curl "${curl_argument[@]}" -X POST -F "file=@${additional_support_file}" "https://api.glennr.nl/api/eus-support" 2> /dev/null | jq -r '.[]' 2> /dev/null)"
              rm --force "${additional_support_file}" &> /dev/null
              set_support_file_upload_result_in_db "${additional_support_file_name}" "${upload_result}"
            fi
          fi
        fi
      else
        upload_result="skipped"
        set_support_file_upload_result_in_db "${support_file_name}" "${upload_result}"
      fi
    fi
  fi
  if [[ "${script_option_support_file}" == 'true' ]]; then
    eus_exit 0
  fi
}

abort_mongodb() {
  unset mongodb_org_v
  skip_mongodb_org_v="true"
  unset add_mongodb_30_repo
  unset add_mongodb_32_repo
  unset add_mongodb_34_repo
  unset add_mongodb_36_repo
  unset add_mongodb_40_repo
  unset add_mongodb_42_repo
  unset add_mongodb_44_repo
  unset add_mongodb_50_repo
  unset add_mongodb_60_repo
  unset add_mongodb_70_repo
  unset add_mongodb_80_repo
  eus_directory_location="/tmp/EUS"
  eus_create_directories "repositories/${mongodb_upgrade_date}"
  apt-get update &> "/tmp/EUS/repositories/${mongodb_upgrade_date}/apt-get-update"
  abort_mongodb_remove_older_mongodb_repositories="true"
  remove_older_mongodb_repositories
  if [[ "${mongodb_org_upgrade_from_version::2}" == "30" ]]; then
    add_mongodb_30_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "32" ]]; then
    add_mongodb_32_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "34" ]]; then
    add_mongodb_34_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "36" ]]; then
    add_mongodb_36_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "40" ]]; then
    add_mongodb_40_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "42" ]]; then
    add_mongodb_42_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "44" ]]; then
    add_mongodb_44_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "50" ]]; then
    add_mongodb_50_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "60" ]]; then
    add_mongodb_60_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "70" ]]; then
    add_mongodb_70_repo="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "80" ]]; then
    add_mongodb_80_repo="true"
  fi
  add_mongodb_repo
}

abort() {
  uos_server_restore_network_application
  if [[ "${mongodb_upgrade_started_success_value}" == 'true' ]] && [[ -n "$(command -v jq)" && -f "${eus_dir}/db/db.json" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '.scripts["'"$script_name"'"].tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [.scripts["'"$script_name"'"].tasks["mongodb-upgrade ('"${mongodb_upgrade_date}"')"][0] + {"status":"failed"}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg script_name "$script_name" --arg mongodb_upgrade_date "$mongodb_upgrade_date" '.scripts[$script_name].tasks += {("mongodb-upgrade (" + $mongodb_upgrade_date + ")"): [.scripts[$script_name].tasks["mongodb-upgrade (" + $mongodb_upgrade_date + ")"][0] + {"status": "failed"}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
    check_unifi_folder_permissions_state="after-abort"
    check_unifi_folder_permissions
  fi
  if [[ -n "${abort_reason}" && "${abort_function_skip_reason}" != 'true' ]]; then echo -e "${RED}#${RESET} ${abort_reason}.. \\n"; fi
  if [[ -n "$(command -v jq)" && -f "${eus_dir}/db/db.json" ]]; then
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      script_aborts="$(jq -r '.scripts."'"${script_name}"'".aborts' "${eus_dir}/db/db.json")"
    else
      script_aborts="$(jq --arg script_name "$script_name" -r '.scripts[$script_name].aborts' "${eus_dir}/db/db.json")"
    fi
    ((script_aborts=script_aborts+1))
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq --arg script_aborts "${script_aborts}" '."scripts"."'"${script_name}"'" += {"aborts": "'"${script_aborts}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg script_name "$script_name" --arg script_aborts "$script_aborts" '.scripts[$script_name] += {"aborts": $script_aborts}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
  if [[ "${unifi_database_move_sucess}" == 'true' ]]; then
    if [[ "${mongodb_upgrade_pre_import_failure}" == 'true' ]]; then revert_mongodb_upgrade_package_changes="true"
    elif [[ "${mongodb_upgrade_import_failure}" == 'true' ]]; then revert_mongodb_upgrade_package_changes="true"
    fi
    if [[ "${revert_mongodb_upgrade_package_changes}" == 'true' && -n "${mongodb_org_upgrade_from_version_with_dots}" ]]; then
      abort_mongodb
      check_dpkg_lock
      if [[ "${glennr_compiled_mongod_purged_server_import}" == 'true' ]]; then
        echo -e "${GRAY_R}#${RESET} Un-installing ${gr_mongod_name}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "${gr_mongod_name}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
          echo -e "${GREEN}#${RESET} Successfully un-installed ${gr_mongod_name}! \\n"
          echo "mongodb-org-server" &>> /tmp/EUS/mongodb/packages_list
          sed -i "/${gr_mongod_name}/d" /tmp/EUS/mongodb/packages_list
        else
          check_unmet_dependencies
          broken_packages_check
          attempt_recover_broken_packages
          add_apt_option_no_install_recommends="true"; get_apt_options
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "${gr_mongod_name}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
            echo -e "${GREEN}#${RESET} Successfully un-installed ${gr_mongod_name}! \\n"
            echo "mongodb-org-server" &>> /tmp/EUS/mongodb/packages_list
            sed -i "/${gr_mongod_name}/d" /tmp/EUS/mongodb/packages_list
          else
            echo -e "${RED}#${RESET} Failed to un-install ${gr_mongod_name}...\\n"
          fi
          get_apt_options
        fi
        if [[ -e "/etc/apt/preferences.d/eus_mongodb-org-server" ]]; then rm --force "/etc/apt/preferences.d/eus_mongodb-org-server" &> /dev/null; fi
      fi
      while read -r mongodb_package; do
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Downgrading ${mongodb_package} back to version ${mongodb_org_upgrade_from_version_with_dots}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}=${mongodb_org_upgrade_from_version_with_dots}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
          echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package}! \\n"
        else
          check_unmet_dependencies
          broken_packages_check
          attempt_recover_broken_packages
          add_apt_option_no_install_recommends="true"; get_apt_options
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}=${mongodb_org_upgrade_from_version_with_dots}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
            echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package}! \\n"
          else
            echo -e "${RED}#${RESET} Failed to downgrade ${mongodb_package}...\\n"
          fi
          get_apt_options
        fi
      done < /tmp/EUS/mongodb/packages_list
    elif [[ "${glennr_compiled_mongod_purged_server}" == 'true' ]]; then
      abort_mongodb
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Re-installing mongodb-org-server..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "mongodb-org-server=${mongodb_org_upgrade_from_version_with_dots}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
        echo -e "${GREEN}#${RESET} Successfully re-installed mongodb-org-server! \\n"
      else
        check_unmet_dependencies
        broken_packages_check
        attempt_recover_broken_packages
        add_apt_option_no_install_recommends="true"; get_apt_options
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "mongodb-org-server=${mongodb_org_upgrade_from_version_with_dots}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}-downgrade-abort.log"; then
          echo -e "${GREEN}#${RESET} Successfully re-installed mongodb-org-server! \\n"
        else
          echo -e "${RED}#${RESET} Failed to re-install mongodb-org-server...\\n"
        fi
        get_apt_options
      fi
    fi
    if [[ -d "${unifi_database_location}" ]]; then
      echo -e "${GRAY_R}#${RESET} Moving \"${unifi_database_location}/\" back to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-abort\"..."
      if mv "${unifi_database_location}" "${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-abort" &>> "${eus_dir}/logs/unifi-database-move-abort-revert.log"; then
        echo -e "${GREEN}#${RESET} Successfully moved \"${unifi_database_location}/\" back to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-abort\"! \\n"
      else
        echo -e "${RED}#${RESET} Failed to move \"${unifi_database_location}\" back to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-abort\"..."
      fi
    fi
    echo -e "${GRAY_R}#${RESET} Moving \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}/\" back to \"${unifi_database_location}\"..."
    if mv "${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}/" "${unifi_database_location}" &>> "${eus_dir}/logs/unifi-database-move-abort-revert.log"; then
      echo -e "${GREEN}#${RESET} Successfully moved \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}/\" back to \"${unifi_database_location}\"! \\n"
    else
      echo -e "${RED}#${RESET} Failed to move \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}/\" back to \"${unifi_database_location}\"..."
    fi
  fi
  if [[ "${mongodb_upgrade_unifi_remove}" == 'true' ]]; then
    unifi_required_packages
    unifi_deb_package_modification
    ignore_unifi_package_dependencies
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}..."
    # shellcheck disable=SC2086
    if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i ${dpkg_ignore_depends_flag} "${unifi_temp}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
      echo -e "${GREEN}#${RESET} Successfully installed UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}! \\n"
      rm --force "${unifi_temp}" &>> /dev/null
    else
      echo -e "${RED}#${RESET} Failed to install UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}...\\n"
    fi
  fi
  if [[ -f "/tmp/EUS/mongodb/unifi_package_list" ]]; then
    while read -r unifi_package; do
      echo -e "${GRAY_R}#${RESET} Starting service ${unifi_package}..."
      if [[ "${unifi_package}" == "unifi" ]]; then check_service_overrides; old_systemd_version_check; check_service_timeoutsec_increase; fi
      if [[ "${limited_functionality}" == 'true' ]]; then
        if [[ "${old_systemd_version}" == 'true' && "${unifi_package}" == "unifi" ]]; then if [[ "${old_systemd_version_check_unifi_restart}" == 'true' ]]; then echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"; else echo -e "${RED}#${RESET} Failed to start service ${unifi_package}... \\n"; fi; elif ! service "${unifi_package}" start &> /dev/null; then echo -e "${RED}#${RESET} Failed to start service ${unifi_package}... \\n"; else echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"; fi
      else
        if [[ "${old_systemd_version}" == 'true' && "${unifi_package}" == "unifi" ]]; then if [[ "${old_systemd_version_check_unifi_restart}" == 'true' ]]; then echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"; else echo -e "${RED}#${RESET} Failed to start service ${unifi_package}... \\n"; fi; elif ! systemctl start "${unifi_package}" &> /dev/null; then echo -e "${RED}#${RESET} Failed to start service ${unifi_package}... \\n"; else echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"; fi
      fi
    done < /tmp/EUS/mongodb/unifi_package_list
  fi
  if [[ -e "/tmp/EUS/mongodb/unhold" && "${unhold_packages}" == 'true' ]]; then
    check_dpkg_lock
    while read -r mongodb_package; do
      echo "${mongodb_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"
    done < "/tmp/EUS/mongodb/unhold"
  fi
  echo -e "\\n\\n${RED}#########################################################################${RESET}\\n"
  if [[ "$(df -B1 / | awk 'NR==2{print $4}')" -le '5368709120' ]]; then echo -e "${YELLOW}#${RESET} You only have $(df -B1 / | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') of disk space available on \"/\"... \\n"; fi
  echo -e "${GRAY_R}#${RESET} An error occurred. Aborting script..."
  echo -e "${GRAY_R}#${RESET} Please contact Glenn R. (AmazedMender16) on the UI Community Forums!"
  echo -e "${GRAY_R}#${RESET} UI Community Thread: https://community.ui.com/questions/ccbc7530-dd61-40a7-82ec-22b17f027776 \\n"
  support_file
  update_eus_db
  cleanup_codename_mismatch_repos
  eus_exit 1
}

eus_create_directories() {
  for dir_name in "$@"; do
    if ! [[ -d "${eus_directory_location}/${dir_name}" ]]; then 
      if ! [[ -d "${eus_dir}/logs" ]]; then 
        if ! mkdir -p "${eus_directory_location}/${dir_name}"; then 
          abort_reason="Failed to create directory ${eus_directory_location}/${dir_name}."; header_red; abort
        fi 
      else 
        if ! mkdir -p "${eus_directory_location}/${dir_name}" &>> "${eus_dir}/logs/create-directories.log"; then 
          abort_reason="Failed to create directory ${eus_directory_location}/${dir_name}."; header_red; abort
       fi 
      fi 
    fi
  done
  eus_directory_location="${eus_dir}"
}

eus_tmp_deb_check() {
  eus_tmp_deb_create_attempts="${eus_tmp_deb_create_attempts:-0}"
  local deb_var="${eus_tmp_deb_var}"
  # shellcheck disable=SC2034
  local deb_name="${eus_tmp_deb_name}"
  if [[ -n "${!deb_var}" && -e "${!deb_var}" ]]; then
    echo -e "$(date +%F-%T.%6N) | EUS temporary deb file for variable '${deb_var}' already exists: ${!deb_var}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
    return 0
  elif [[ -z "${!deb_var}" ]]; then
    eval "${deb_var}=\"\$(mktemp --tmpdir=\"\${eus_tmp_directory_location}\" \"\${deb_name}_XXXXX.deb\" 2>> \"\${eus_dir}/logs/create-tmp-dir-file.log\")\""
    echo -e "$(date +%F-%T.%6N) | Creating EUS temporary deb file for variable '${deb_var}': ${!deb_var}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
  fi
  if [[ -e "${!deb_var}" ]]; then
    if [[ "${!deb_var}" != "${eus_tmp_created_deb_location}" ]]; then
      eus_tmp_created_deb_location="${!deb_var}"
      echo -e "$(date +%F-%T.%6N) | EUS temporary deb file for variable '${deb_var}' created: ${!deb_var}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
    fi
  else
    unset "${deb_var}"
    ((eus_tmp_deb_create_attempts++))
    if [[ "${eus_tmp_deb_create_attempts}" -le "3" ]]; then
      echo -e "$(date +%F-%T.%6N) | Retrying to create the EUS temporary deb file for variable '${deb_var}'... (Attempt ${eus_tmp_deb_create_attempts})" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
      eus_tmp_deb_check
    else
      echo -e "$(date +%F-%T.%6N) | Failed to create the EUS temporary deb file for variable '${deb_var}' after 3 attempts..." &>> "${eus_dir}/logs/create-tmp-dir-file.log"
      abort_reason="Failed to create the EUS temporary deb file for variable '${deb_var}' after 3 attempts."
      abort
    fi
  fi
}

eus_tmp_directory_check() {
  if [[ "${eus_tmp_directory_cleanup_done}" != 'true' ]] || [[ "${eus_tmp_directory_cleanup}" == 'true' ]]; then find "${eus_dir}/tmp/" -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} + 2> /dev/null; eus_tmp_directory_cleanup_done="true"; fi
  if [[ "${eus_tmp_directory_cleanup}" == 'true' ]]; then return 0; fi
  eus_tmp_directory_create_attempts="${eus_tmp_directory_create_attempts:-0}"
  if [[ -n "${eus_tmp_directory_location}" && -d "${eus_tmp_directory_location}" ]]; then
    echo -e "$(date +%F-%T.%6N) | EUS temporary directory already exists: ${eus_tmp_directory_location}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
    if [[ -n "${eus_tmp_deb_var}" && -n "${eus_tmp_deb_name}" ]]; then eus_tmp_deb_check; fi
    return 0
  elif [[ -z "${eus_tmp_directory_location}" ]]; then
    eus_tmp_directory_location="$(mktemp -d "$(date +%Y%m%d)_XXXXX" --tmpdir="${eus_dir}/tmp/" 2>> "${eus_dir}/logs/create-tmp-dir-file.log")"
    echo -e "$(date +%F-%T.%6N) | Creating EUS temporary directory: ${eus_tmp_directory_location}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
  fi
  if [[ -d "${eus_tmp_directory_location}" ]]; then
    if [[ "${eus_tmp_directory_location}" != "${eus_tmp_created_directory_location}" ]]; then eus_tmp_created_directory_location="${eus_tmp_directory_location}"; echo -e "$(date +%F-%T.%6N) | EUS temporary directory created: ${eus_tmp_directory_location}" &>> "${eus_dir}/logs/create-tmp-dir-file.log"; fi
  else
    unset eus_tmp_directory_location
    ((eus_tmp_directory_create_attempts++))
    if [[ "${eus_tmp_directory_create_attempts}" -le 3 ]]; then
      echo -e "$(date +%F-%T.%6N) | Retrying to create the EUS temporary directory... (Attempt ${eus_tmp_directory_create_attempts})" &>> "${eus_dir}/logs/create-tmp-dir-file.log"
      eus_tmp_directory_check
    else
      echo -e "$(date +%F-%T.%6N) | Failed to create the EUS temporary directory after 3 attempts..." &>> "${eus_dir}/logs/create-tmp-dir-file.log"
      abort_reason="Failed to create the EUS temporary directory after 3 attempts."
      abort
    fi
  fi
  if [[ -n "${eus_tmp_deb_var}" && -n "${eus_tmp_deb_name}" ]]; then eus_tmp_deb_check; fi
}

eus_directories() {
  eus_dir_value
  if [[ "${eus_dir}" == '/srv/EUS' ]]; then if findmnt -no OPTIONS "$(df --output=target /srv | tail -1)" | grep -ioq "ro"; then eus_dir='/usr/lib/EUS'; fi; fi
  eus_directory_location="${eus_dir}"
  eus_create_directories "db" "logs" "tmp"
  if ! rm -rf /tmp/EUS &> /dev/null; then abort_reason="Failed to remove /tmp/EUS."; header_red; abort; fi
  eus_directory_location="/tmp/EUS"
  eus_create_directories "requirement" "sites" "accounts" "application" "apt" "dpkg" "firmware" "repository" "downloads" "apt" "upgrade" "mongodb"
  grep -riIl "unifi-[0-9].[0-9]" /etc/apt/sources.list* &> /tmp/EUS/repository/unifi-repo-file
  if [[ -f /usr/lib/version ]]; then if grep -iq "UCK.mtk7623" /usr/lib/version &> /dev/null; then cloudkey_generation="1"; fi; fi
  if ! [[ -d "/etc/apt/keyrings" ]]; then if ! install -m "0755" -d "/etc/apt/keyrings" &>> "${eus_dir}/logs/keyrings-directory-creation.log"; then if ! mkdir -p "/etc/apt/keyrings" &>> "${eus_dir}/logs/keyrings-directory-creation.log"; then abort_reason="Failed to create /etc/apt/keyrings."; abort; fi; fi; if ! [[ -s "${eus_dir}/logs/keyrings-directory-creation.log" ]]; then rm --force "${eus_dir}/logs/keyrings-directory-creation.log"; fi; fi
  if [[ "$(command -v stat)" ]]; then tmp_permissions="$(stat -c '%a' /tmp)"; echo -e "$(date +%F-%T.%6N) | \"/tmp\" has permissions \"${tmp_permissions}\"..." &>> "${eus_dir}/logs/update-tmp-permissions.log"; fi
  # shellcheck disable=SC2012
  if [[ "${tmp_permissions}" != '1777' ]]; then if [[ -z "${tmp_permissions}" ]]; then echo -e "$(date +%F-%T.%6N) | \"/tmp\" has permissions \"$(ls -ld /tmp | awk '{print $1}')\"..." &>> "${eus_dir}/logs/update-tmp-permissions.log"; fi; chmod 1777 /tmp &>> "${eus_dir}/logs/update-tmp-permissions.log"; fi
  if [[ -n "$(find /etc/apt/sources.list.d/ -name "*.sources" -print -quit 2>/dev/null)" ]]; then use_deb822_format="true"; fi
  if [[ "${use_deb822_format}" == 'true' ]]; then source_file_format="sources"; else source_file_format="list"; fi
  eus_tmp_directory_check
}

script_logo() {
  cat << "EOF"
  _______________ ___  _________   ____ ___            .___       __          
  \_   _____/    |   \/   _____/  |    |   \______   __| _/____ _/  |_  ____  
   |    __)_|    |   /\_____  \   |    |   /\____ \ / __ |\__  \\   __\/ __ \ 
   |        \    |  / /        \  |    |  / |  |_> > /_/ | / __ \|  | \  ___/ 
  /_______  /______/ /_______  /  |______/  |   __/\____ |(____  /__|  \___  >
          \/                 \/             |__|        \/     \/          \/ 

EOF
}

start_script_header() {
  header
  script_logo
  echo -e "    UniFi Easy Update Script!"
  echo -e "\\n${GRAY_R}#${RESET} Starting the Easy Update Script.."
  echo -e "${GRAY_R}#${RESET} Thank you for using my Easy Update Script :-)\\n\\n"
}

start_script() {
  script_location="${BASH_SOURCE[0]}"
  script_file_name="$(basename "${BASH_SOURCE[0]}")"
  if ! [[ -f "${script_location}" ]]; then header_red; echo -e "${YELLOW}#${RESET} The script needs to be saved on the disk in order to work properly, please follow the instructions...\\n${YELLOW}#${RESET} Usage: curl -sO https://get.glennr.nl/unifi/update/unifi-update.sh && bash unifi-update.sh\\n\\n"; eus_exit 1; fi
  script_name="$(grep -i "# Script" "${script_location}" | head -n 1 | cut -d'|' -f2 | sed -e 's/^ //g')"
  script_name_safe="$(printf '%s' "${script_name}" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9]/-/g' -e 's/-\+/-/g' -e 's/^-//' -e 's/-$//')"
  start_script_header
  eus_acquire_lock
  eus_directories
  if [[ "${update_at_start_script}" != 'true' ]]; then update_at_start_script="true"; update_eus_db; fi
  if pgrep -f unattended-upgrade &> /dev/null; then if systemctl stop unattended-upgrades &>> "${eus_dir}/logs/unattended-upgrades.log"; then stopped_unattended_upgrade="true"; fi; fi
}
start_script
check_dns
check_apt_listbugs
check_for_block_page

help_script() {
  check_apt_listbugs
  if command -v jq >/dev/null 2>&1; then help_menu_net_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest" 2>/dev/null | jq -r '.latest_release // empty' 2>/dev/null)"; else help_menu_net_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest" 2>/dev/null | sed -n 's/.*"latest_release":"\([^"]*\)".*/\1/p')"; fi
  help_menu_net_release="${help_menu_net_release:-10.3.58}"
  if command -v jq >/dev/null 2>&1; then help_menu_uos_server_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest" 2>/dev/null | jq -r '.latest_release // empty' 2>/dev/null)"; else help_menu_uos_server_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest" 2>/dev/null | sed -n 's/.*"latest_release":"\([^"]*\)".*/\1/p')"; fi
  help_menu_uos_server_release="${help_menu_uos_server_release:-5.1.15}"
  if [[ "${script_option_help}" == 'true' ]]; then header; script_logo; else echo -e "${GRAY_R}----${RESET}\\n"; fi
  echo -e "    Easy UniFi Network Application Install Script assistance\\n"
  echo -e "
  Script usage:
  bash ${script_file_name} [options]
  
  Script options:
    --skip                      Skip most user interactive questions.
    --unifi-version [argument]  Use with --skip to upgrade the UniFi Network Application non-interactively.
                                example:
                                --unifi-version ${help_menu_net_release}
                                --unifi-version latest
    --uos-version [argument]    Use with --skip to upgrade the UniFi OS Server non-interactively.
                                example:
                                --uos-version ${help_menu_uos_server_release}
                                --uos-version latest
    --archive-alerts            Archive all alerts from the UniFi Network Application.
    --delete-events             Delete all events from the UniFi Network Application.
    --do-not-start-unifi        Automatically stop the UniFi Network Application post updates.
    --check-default-networks    Automatically check and cleanup sites with multiple default LAN networks.
    --exit                      Automatically exit the script after completing --check-default-networks.
    --custom-url [argument]     Manually provide a UniFi Network Application download URL.
                                example:
                                --custom-url https://dl.ui.com/unifi/${help_menu_net_release}/unifi_sysvinit_all.deb
    --support-file              Generate a support file for debugging by Glenn R.
    --help                      Shows this information :)\\n\\n"
  eus_exit 0
}

rm --force /tmp/EUS/script_options &> /dev/null

while [ -n "$1" ]; do
  case "$1" in
  --skip)
       script_option_skip="true"
       echo "--skip" &>> /tmp/EUS/script_options;;
  --archive-alerts)
       script_option_archive_alerts="true"
       echo "--archive-alerts" &>> /tmp/EUS/script_options;;
  --delete-events)
       script_option_delete_events="true"
       echo "--delete-events" &>> /tmp/EUS/script_options;;
  --do-not-start-unifi)
       script_option_do_not_start_unifi="true"
       echo "--do-not-start-unifi" &>> /tmp/EUS/script_options;;
  --check-default-networks)
       check_multiple_default_lan_networks="true"
       echo -e "$(date +%F-%T.%6N) | Script option --check-default-lans was used, changing variable check_multiple_default_lan_networks to true..." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
       echo "--check-default-networks" &>> /tmp/EUS/script_options;;
  --exit)
       exit_after_check_multiple_default_lan_networks="true"
       echo "--exit" &>> /tmp/EUS/script_options;;
  --custom-url)
       if [[ -n "${2}" ]]; then if echo "${2}" | grep -ioq ".deb"; then custom_url_down_provided="true"; custom_download_url="${2}"; else header_red; echo -e "${RED}#${RESET} Provided URL does not have the 'deb' extension...\\n"; help_script; fi; fi
       script_option_custom_url="true"
       if [[ "${custom_url_down_provided}" == 'true' ]]; then echo "--custom-url ${2}" &>> /tmp/EUS/script_options; else echo "--custom-url" &>> /tmp/EUS/script_options; fi;;
  --unifi-version)
       if [[ -n "${2}" ]]; then if [[ "${2}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then application_version="${2}"; elif [[ "${2}" == "latest" ]]; then application_version="${2}"; else header_red; echo -e "${RED}#${RESET} ${2} is not a valid version...\\n"; help_script; fi; fi
       script_option_unifi_version="true"
       echo "--unifi-version ${2}" &>> /tmp/EUS/script_options;;
  --uos-version)
       if [[ -n "${2}" ]]; then if [[ "${2}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then uos_server_version="${2}"; elif [[ "${2}" == "latest" ]]; then uos_server_version="${2}"; else header_red; echo -e "${RED}#${RESET} ${2} is not a valid version...\\n"; help_script; fi; fi
       script_option_uos_version="true"
       echo "--uos-version ${2}" &>> /tmp/EUS/script_options;;
  --help)
       script_option_help="true"
       help_script;;
  --debug)
       script_option_debug="true";;
  --support-file)
       script_option_support_file="true"
       support_file;;
  esac
  shift
done

# Check script options.
if [[ -f /tmp/EUS/script_options && -s /tmp/EUS/script_options ]]; then IFS=" " read -r script_options <<< "$(tr '\r\n' ' ' < /tmp/EUS/script_options)"; fi

# Create EUS database.
create_eus_database() {
  eus_create_directories "db"
  if [[ -z "$(command -v jq)" ]]; then return "1"; fi
  if ! [[ -s "${eus_dir}/db/db.json" ]] || ! jq empty "${eus_dir}/db/db.json" > /dev/null 2>&1; then
    uuid="$(cat /proc/sys/kernel/random/uuid 2>> /dev/null)"; if [[ -z "${uuid}" ]]; then uuid="$(uuidgen -r 2>> /dev/null)"; fi
    architecture="$("$(which dpkg)" --print-architecture)"
    jq -n \
      --arg uuid "${uuid}" \
      --arg os_codename "${os_codename}" \
      --arg architecture "${architecture}" \
      --arg script_name "${script_name}" \
      '
      {
        "database": {
          "uuid": "'"${uuid}"'",
          "support-file-upload": "false",
          "opt-in-requests": "0",
          "opt-in-rotations": "0",
          "distribution": "'"${os_codename}"'",
          "architecture": "'"${architecture}"'"
        },
        "scripts": {
          "'"${script_name}"'": {
            "aborts": "0",
            "success": "0",
            "total-runs": "0",
            "last-run": "'"$(date +%s)"'",
            "versions-ran": ["'"$(grep -im1 "# Script Version" "${script_location}" | awk -F'|' '{gsub(/[[:space:]]/, "", $2); print $2}')"'"],
            "support": {}
          }
        }
      }
      | if "'"${script_name}"'" == "UniFi Network Easy Update Script" or "'"${script_name}"'" == "UniFi Network Easy Installation Script" then
          .scripts["'"${script_name}"'"] |= . + {
            (
              if "'"${script_name}"'" == "UniFi Network Easy Update Script" then
                "upgrade-path"
              elif "'"${script_name}"'" == "UniFi Network Easy Installation Script" then
                "install-version"
              else
                empty
              end
            ): []
          }
        else
          .
        end
    ' &> "${eus_dir}/db/db.json"
  else
    jq --arg script_name "${script_name}" '
      .scripts |=
      if has("'"${script_name}"'") then
        .
      else
        .["'"${script_name}"'"] = {
          "aborts": "0",
          "success": "0",
          "total-runs": "0",
          "last-run": "'"$(date +%s)"'",
          "versions-ran": ["'"$(grep -im1 "# Script Version" "${script_location}" | awk -F'|' '{gsub(/[[:space:]]/, "", $2); print $2}')"'"],
          "support": {}
        } +
        (
          if "'"${script_name}"'" == "UniFi Network Easy Update Script" then
            {"upgrade-path": []}
          elif "'"${script_name}"'" == "UniFi Network Easy Installation Script" then
            {"install-version": []}
          else
            {}
          end
        )
      end
    '  "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    eus_database_move
  fi
}
create_eus_database

if [[ "$(find /etc/apt/ -name "*.list" -type f -print0 | xargs -0 cat | grep -c "downloads-distro.mongodb.org")" -gt 0 ]]; then
  grep -riIl "downloads-distro.mongodb.org" /etc/apt/ &>> /tmp/EUS/repository/dead_mongodb_repository
  while read -r glennr_mongo_repo; do
    sed -i '/downloads-distro.mongodb.org/d' "${glennr_mongo_repo}" 2> /dev/null
	if ! [[ -s "${glennr_mongo_repo}" ]]; then
      rm --force "${glennr_mongo_repo}" 2> /dev/null
    fi
  done < /tmp/EUS/repository/dead_mongodb_repository
  rm --force /tmp/EUS/repository/dead_mongodb_repository
fi

# Original release of the Glenn R. APT Repository was /ubuntu and /debian, decided to get rid of that.
glennr_mongod_original_check() {
  while read -r glennr_repo_list; do
    if grep -qriIl "apt.glennr.nl/debian" "${glennr_repo_list}"; then
      sed -i 's/\/debian/\/repo/g' "${glennr_repo_list}" &> /dev/null
    elif grep -qriIl "apt.glennr.nl/ubuntu" "${glennr_repo_list}"; then
      sed -i 's/\/debian/\/repo/g' "${glennr_repo_list}" &> /dev/null
    fi
  done < <(grep -riIl "apt.glennr.nl/debian\\|apt.glennr.nl/ubuntu" /etc/apt/)
}
if grep -qriIl "apt.glennr.nl/debian\\|apt.glennr.nl/ubuntu" /etc/apt/; then glennr_mongod_original_check; fi

# Glenn R. MongoDB repository changes
glennr_mongod_repository_check() {
  if [[ "$(jq -r '.database["glennr-mongod-repository-check"]' "${eus_dir}/db/db.json" 2> /dev/null)" -lt "1733356800" ]]; then
    while read -r glennr_repo_list; do
      if [[ "${glennr_mongod_repository_check_date}" != "true" ]]; then echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/glennr-apt-repository-update.log"; glennr_mongod_repository_check_date="true"; fi
      if [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" -gt "1" ]] || [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" == "1" && "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f2)" -ge "6" ]]; then
        apt-get update -o Dir::Etc::SourceList="${glennr_repo_list}" --allow-releaseinfo-change &>> "${eus_dir}/logs/glennr-apt-repository-update.log"
      else
        apt-get update -o Dir::Etc::SourceList="${glennr_repo_list}" &>> "${eus_dir}/logs/glennr-apt-repository-update.log"
      fi
    done < <(grep -riIl "apt.glennr.nl" /etc/apt/)
    glennr_mongod_repository_check_time="$(date +%s)"
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq --arg glennr_mongod_repository_check_time "${glennr_mongod_repository_check_time}" '."database" += {"glennr-mongod-repository-check": "'"${glennr_mongod_repository_check_time}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg glennr_mongod_repository_check_time "$glennr_mongod_repository_check_time" '.database += {"glennr-mongod-repository-check": $glennr_mongod_repository_check_time}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}
if grep -qriIl "apt.glennr.nl" /etc/apt/; then glennr_mongod_repository_check; fi

# Remove older mongodb-key-check-time value, now lives in db.json
if [[ -e "${eus_dir}/data/mongodb-key-check-time" ]]; then rm --force "${eus_dir}/data/mongodb-key-check-time"; if [[ -d "${eus_dir}/data/" && -z "$(ls -A "${eus_dir}/data/")" ]]; then rmdir "${eus_dir}/data"; fi; fi

# Check if DST_ROOT certificate exists
if grep -siq "^mozilla/DST_Root" /etc/ca-certificates.conf; then
  echo -e "${GRAY_R}#${RESET} Detected DST_Root certificate..."
  if sed -i '/^mozilla\/DST_Root_CA_X3.crt$/ s/^/!/' /etc/ca-certificates.conf; then
    echo -e "${GREEN}#${RESET} Successfully commented out the DST_Root certificate! \\n"
    update-ca-certificates &> /dev/null
  else
    echo -e "${RED}#${RESET} Failed to comment out the DST_Root certificate... \\n"
  fi
fi

# Check if apt-key is deprecated
aptkey_depreciated() {
  if [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" -gt "2" ]] || [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" == "2" && "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f2)" -ge "2" ]]; then apt_key_deprecated="true"; fi
  if [[ "${apt_key_deprecated}" != 'true' ]]; then
    apt-key list >/tmp/EUS/aptkeylist 2>&1
    if grep -ioq "apt-key is deprecated" /tmp/EUS/aptkeylist; then apt_key_deprecated="true"; fi
    rm --force /tmp/EUS/aptkeylist
  fi
}
aptkey_depreciated

# Cleanup EUS logs
while read -r log_file; do
  if [[ -f "${log_file}" ]]; then
    log_file_size="$(stat -c%s "${log_file}")"
    if [[ "${log_file_size}" -gt "10485760" ]]; then
      tail -n1000 "${log_file}" &> "${log_file}.tmp"
      mv "${log_file}.tmp" "${log_file}"
    fi
  fi
done < <(find "${eus_dir}/logs/" -type f 2> /dev/null)

start_application_upgrade() {
  header
  echo -e "${GRAY_R}#${RESET} Starting the UniFi Network Application update! \\n\\n"
  sleep 2
}

# Set architecture
architecture="$("$(which dpkg)" --print-architecture)"
if [[ "${architecture}" == 'i686' ]]; then architecture="i386"; fi
if [[ "${architecture}" == 'arm64' ]]; then gr_mongod_name="mongod-armv8"; fi
if [[ "${architecture}" == 'amd64' ]]; then gr_mongod_name="mongod-amd64"; fi
if [[ -z "${gr_mongod_name}" ]]; then gr_mongod_name="mongod-armv8"; echo -e "$(date +%F-%T.%6N) | Variable gr_mongod_name was empty..." &>> "${eus_dir}/logs/variables.log"; fi
if [[ -n "$(command -v jq)" && -e "${eus_dir}/db/db.json" ]]; then
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq '."database" += {"architecture": "'"${architecture}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq --arg architecture "$architecture" '.database.architecture = $architecture' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
fi

# Check AVX or not
if [[ "${architecture}" != 'arm64' ]]; then
  if ( ! (lscpu 2>/dev/null | grep -iq "avx") && (lscpu 2>/dev/null | grep -iq "sse4_2") ) || ( ! (grep -iq "avx" /proc/cpuinfo) && (grep -iq "sse4_2" /proc/cpuinfo) ); then glennr_mongod_compatible="true"; fi
  if (lscpu 2>/dev/null | grep -iq "avx2") || (grep -iq "avx2" /proc/cpuinfo); then avx_compatible="true"; glennr_mongod_compatible="true"; fi
  if (lscpu 2>/dev/null | grep -iq "avx") || (grep -iq "avx" /proc/cpuinfo); then avx_compatible="true"; glennr_mongod_compatible="true"; fi
  if ( (lscpu 2>/dev/null | grep -iq "avx") && (lscpu 2>/dev/null | grep -iq "sse4_2") ) || ( (grep -iq "avx" /proc/cpuinfo) && (grep -iq "sse4_2" /proc/cpuinfo) ); then official_mongodb_compatible="true"; fi
else  
  if ! (lscpu 2>/dev/null | grep -iq "avx") || ! grep -iq "avx" /proc/cpuinfo; then glennr_mongod_compatible="true"; fi
fi

# Get distro.
get_distro() {
  if [[ -z "$(command -v lsb_release)" ]] || [[ "${skip_use_lsb_release}" == 'true' ]]; then
    if [[ -f "/etc/os-release" ]]; then
      if grep -iq VERSION_CODENAME /etc/os-release; then
        os_codename="$(grep VERSION_CODENAME /etc/os-release | sed 's/VERSION_CODENAME//g' | tr -d '="' | tr '[:upper:]' '[:lower:]')"
        os_id="$(grep ^"ID=" /etc/os-release | sed 's/ID//g' | tr -d '="' | tr '[:upper:]' '[:lower:]')"
      elif ! grep -iq VERSION_CODENAME /etc/os-release; then
        os_codename="$(grep PRETTY_NAME /etc/os-release | sed 's/PRETTY_NAME=//g' | tr -d '="' | awk '{print $4}' | sed 's/\((\|)\)//g' | sed 's/\/sid//g' | tr '[:upper:]' '[:lower:]')"
        os_id="$(grep -io "debian\\|ubuntu" /etc/os-release | tr '[:upper:]' '[:lower:]' | head -n1)"
        if [[ -z "${os_codename}" ]]; then
          os_codename="$(grep PRETTY_NAME /etc/os-release | sed 's/PRETTY_NAME=//g' | tr -d '="' | awk '{print $3}' | sed 's/\((\|)\)//g' | sed 's/\/sid//g' | tr '[:upper:]' '[:lower:]')"
        fi
      fi
    fi
  else
    os_codename="$(lsb_release --codename --short | tr '[:upper:]' '[:lower:]')"
    os_id="$(lsb_release --id --short | tr '[:upper:]' '[:lower:]')"
    if [[ "${os_codename}" == 'n/a' ]] || [[ -z "${os_codename}" ]]; then
      skip_use_lsb_release="true"
      get_distro
      return
    elif [[ "${os_codename}" == 'lts' ]]; then
      os_codename="$(grep -io "wheezy\\|jessie\\|stretch\\|buster\\|bullseye\\|bookworm\\|trixie\\|forky\\|precise\\|trusty\\|xenial\\|bionic\\|cosmic\\|disco\\|eoan\\|focal\\|groovy\\|hirsute\\|impish\\|jammy\\|kinetic\\|lunar\\|mantic\\|noble\\|oracular\\|plucky\\|questing\\|resolute\\|stonking" /etc/os-release | tr '[:upper:]' '[:lower:]' | awk '!NF || !seen[$0]++' | head -n1)"
    fi
  fi
  if [[ "${unsupported_no_modify}" != 'true' ]]; then
    if [[ ! "${os_id}" =~ (ubuntu|debian) ]] && [[ -e "/etc/os-release" ]]; then os_id="$(grep -io "debian\\|ubuntu" /etc/os-release | tr '[:upper:]' '[:lower:]' | head -n1)"; fi
    if [[ "${os_codename}" =~ ^(precise|maya|luna|toutatis)$ ]]; then repo_codename="precise"; os_codename="precise"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(trusty|qiana|rebecca|rafaela|rosa|freya|belenos)$ ]]; then repo_codename="trusty"; os_codename="trusty"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(xenial|sarah|serena|sonya|sylvia|loki|flidas)$ ]]; then repo_codename="xenial"; os_codename="xenial"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(bionic|tara|tessa|tina|tricia|hera|juno|etiona)$ ]]; then repo_codename="bionic"; os_codename="bionic"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(focal|ulyana|ulyssa|uma|una|odin|jolnir|nabia)$ ]]; then repo_codename="focal"; os_codename="focal"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(jammy|vanessa|vera|victoria|virginia|horus|cade|aramo)$ ]]; then repo_codename="jammy"; os_codename="jammy"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(noble|wilma|xia|zara|zena|scootski|circe|ecne)$ ]]; then repo_codename="noble"; os_codename="noble"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(oracular)$ ]]; then repo_codename="oracular"; os_codename="oracular"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(plucky)$ ]]; then repo_codename="plucky"; os_codename="plucky"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(questing)$ ]]; then repo_codename="questing"; os_codename="questing"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(resolute|adrien)$ ]]; then repo_codename="resolute"; os_codename="resolute"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(stonking)$ ]]; then repo_codename="stonking"; os_codename="stonking"; os_id="ubuntu"
    elif [[ "${os_codename}" =~ ^(jessie|betsy)$ ]]; then repo_codename="jessie"; os_codename="jessie"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(stretch|continuum|helium|cindy|tyche|ascii)$ ]]; then repo_codename="stretch"; os_codename="stretch"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(buster|debbie|parrot|engywuck-backports|engywuck|deepin|lithium|beowulf|po-tolo|nibiru|amber|eagle)$ ]]; then repo_codename="buster"; os_codename="buster"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(bullseye|kali-rolling|elsie|ara|beryllium|chimaera|orion-belt|byzantium|xenon|tiger)$ ]]; then repo_codename="bullseye"; os_codename="bullseye"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(bookworm|lory|faye|boron|beige|preslee|daedalus|crimson|vapour|shockworm|yirmiuc)$ ]]; then repo_codename="bookworm"; os_codename="bookworm"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(trixie|carbon|excalibur|seven-sisters|gigi|yirmibes|twilight|echo)$ ]]; then repo_codename="trixie"; os_codename="trixie"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(forky|freia|freia ceres|tiamat)$ ]]; then repo_codename="forky"; os_codename="forky"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(duke)$ ]]; then repo_codename="duke"; os_codename="duke"; os_id="debian"
    elif [[ "${os_codename}" =~ ^(unstable|rolling|nest)$ ]]; then repo_codename="unstable"; os_codename="unstable"; os_id="debian"
    else
      repo_codename="${os_codename}"
      if [[ -n "$(command -v jq)" ]]; then
        list_of_distro_versions="$(curl "${curl_argument[@]}" --fail --retry 1 --max-time 5 "https://api.glennr.nl/api/list-versions?list-all" 2> /dev/null | jq -r '.[]' 2> /dev/null | grep -E '^[a-z-]+$')"
      else
        list_of_distro_versions="$(curl "${curl_argument[@]}" --fail --retry 1 --max-time 5 "https://api.glennr.nl/api/list-versions?list-all" 2> /dev/null | tr ',' '\n' | sed 's/[][" ]//g' | grep -E '^[a-z-]+$')"
      fi
      known_codenames="$(echo "${list_of_distro_versions}" | paste -sd'|')"
      if [[ -z "${known_codenames}" ]]; then known_codenames="xenial|bionic|focal|jammy|noble|oracular|plucky|questing|resolute|stonking|jessie|stretch|buster|bullseye|bookworm|trixie|forky|duke"; fi
      original_codename="${os_codename}"
      for base_id in UBUNTU DEBIAN; do
        base_codename="$(sed -n "s/^${base_id}_CODENAME=//p" /etc/os-release 2> /dev/null | tr -d '"' | tr '[:upper:]' '[:lower:]')"
        if [[ "${base_codename}" =~ ^(${known_codenames})$ ]]; then
          repo_codename="${base_codename}"; os_codename="${base_codename}"; os_id="${base_id,,}"
          if [[ "${original_codename}" != "${base_codename}" && "${unknown_match_reported}" != 'true' ]]; then
            original_id="$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')"
            full_os_details="$(sed ':a;N;$!ba;s/\n/\\n/g' /etc/os-release | sed 's/"/\\"/g')"
            curl "${curl_argument[@]}" --retry 1 --max-time 10 -X POST -H "Content-Type: application/json" -d "{\"report-type\": \"unknown-match\", \"distribution\": \"${original_id}\", \"codename\": \"${original_codename}\", \"matched-distribution\": \"${os_id}\", \"matched-codename\": \"${base_codename}\", \"script-name\": \"${script_name}\", \"script-version\": \"${local_version}\", \"full-os-details\": \"${full_os_details}\"}" https://api.glennr.nl/api/missing-distro-support &> /dev/null
            unknown_match_reported="true"
          fi
          break
        fi
      done
    fi
    if [[ -n "$(command -v jq)" && "$(jq -r '.database.distribution' "${eus_dir}/db/db.json" 2> /dev/null)" != "${os_codename}" ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '."database" += {"distribution": "'"${os_codename}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg os_codename "$os_codename" '.database.distribution = $os_codename' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
  fi
}
get_distro

get_repo_url() {
  unset archived_repo
  if [[ "${os_codename}" != "${repo_codename}" ]]; then os_codename="${repo_codename}"; os_codename_changed="true"; fi
  if "$(which dpkg)" -l apt 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then apt_package_version="$(dpkg-query --showformat='${version}' --show apt 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)"; fi
  if "$(which dpkg)" -l apt-transport-https 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${force_http_repositories}" != 'true' ]] || [[ "${apt_package_version::2}" -ge "15" && "${force_http_repositories}" != 'true' ]]; then
    http_or_https="https"
    add_repositories_http_or_https="http[s]*"
    if [[ "${copied_source_files}" == 'true' ]]; then
      while read -r revert_https_repo_needs_http_file; do
        if [[ "${revert_https_repo_needs_http_file}" == 'source.list' ]]; then
          mv "${revert_https_repo_needs_http_file}" "/etc/apt/source.list" &>> "${eus_dir}/logs/revert-https-repo-needs-http.log"
        else
          mv "${revert_https_repo_needs_http_file}" "/etc/apt/source.list.d/$(basename "${revert_https_repo_needs_http_file}")" &>> "${eus_dir}/logs/revert-https-repo-needs-http.log"
        fi
      done < <(find "${eus_dir}/repositories" -type f -name "*.list")
    fi
  else
    http_or_https="http"
    add_repositories_http_or_https="http"
  fi
  if "$(which dpkg)" -l curl 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    if [[ "$(command -v jq)" ]]; then distro_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/distro?status" 2> /dev/null | jq -r '.availability' 2> /dev/null)"; else distro_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/distro?status" 2> /dev/null | grep -oP '(?<="availability":")[^"]+')"; fi
    if [[ "${distro_api_status}" == "OK" ]]; then
      if [[ "${http_or_https}" == "http" ]]; then api_repo_url_procotol="&protocol=insecure"; fi
      if [[ "${use_raspberrypi_repo}" == 'true' ]]; then os_id="raspbian"; if [[ "${architecture}" == 'arm64' ]]; then repo_arch_value="arch=arm64"; fi; unset use_raspberrypi_repo; fi
      distro_api_output="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/distro?distribution=${os_id}&version=${os_codename}&architecture=${architecture}${api_repo_url_procotol}" 2> /dev/null)"
      if [[ "$(command -v jq)" ]]; then archived_repo="$(echo "${distro_api_output}" | jq -r '.codename_eol')"; else archived_repo="$(echo "${distro_api_output}" | grep -oP '"codename_eol":\s*\K[^,}]+')"; fi
      if [[ "${get_repo_url_security_url}" == "true" ]]; then get_repo_url_url_argument="security_repository"; unset get_repo_url_security_url; else get_repo_url_url_argument="repository"; fi
      if [[ "$(command -v jq)" ]]; then repo_url="$(echo "${distro_api_output}" | jq -r ".${get_repo_url_url_argument}")"; else repo_url="$(echo "${distro_api_output}" | grep -oP "\"${get_repo_url_url_argument}\":\s*\"\K[^\"]+")"; fi
      distro_api="true"
    else
      if [[ "${os_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        if curl "${curl_argument[@]}" "${http_or_https}://old-releases.ubuntu.com/ubuntu/dists/" 2> /dev/null | grep -iq "${os_codename}" 2> /dev/null; then archived_repo="true"; fi
        if [[ "${architecture}" =~ (amd64|i386) ]]; then
          if [[ "${archived_repo}" == "true" ]]; then
            repo_url="${http_or_https}://old-releases.ubuntu.com/ubuntu"
          else
            if [[ "${get_repo_url_security_url}" == "true" ]]; then
              repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
              unset get_repo_url_security_url
            else
              repo_url="${http_or_https}://archive.ubuntu.com/ubuntu"
            fi
          fi
        else
          if [[ "${archived_repo}" == "true" ]]; then repo_url="${http_or_https}://old-releases.ubuntu.com/ubuntu"; else repo_url="${http_or_https}://ports.ubuntu.com"; fi
        fi
      elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        if curl "${curl_argument[@]}" "${http_or_https}://archive.debian.org/debian/dists/" 2> /dev/null | grep -iq "${os_codename}" 2> /dev/null; then archived_repo="true"; fi
        if [[ "${archived_repo}" == "true" ]]; then repo_url="${http_or_https}://archive.debian.org/debian"; else repo_url="${http_or_https}://deb.debian.org/debian"; fi
        if [[ "${architecture}" == 'armhf' ]]; then
          repo_arch_value="arch=armhf"
          #if curl "${curl_argument[@]}" "${http_or_https}://legacy.raspbian.org/raspbian/dists/" 2> /dev/null | grep -iq "${os_codename}" 2> /dev/null; then archived_raspbian_repo="true"; fi
          #if [[ "${archived_raspbian_repo}" == "true" ]]; then raspbian_repo_url="${http_or_https}://legacy.raspbian.org/raspbian"; else raspbian_repo_url="${http_or_https}://archive.raspbian.org/raspbian"; fi
        fi
        if [[ "${use_raspberrypi_repo}" == 'true' ]]; then
          if [[ "${architecture}" == 'arm64' ]]; then repo_arch_value="arch=arm64"; fi
          if curl "${curl_argument[@]}" "${http_or_https}://legacy.raspbian.org/raspbian/dists/" 2> /dev/null | grep -iq "${os_codename}" 2> /dev/null; then archived_repo="true"; fi
          if [[ "${archived_repo}" == "true" ]]; then repo_url="${http_or_https}://legacy.raspbian.org/raspbian"; else repo_url="${http_or_https}://archive.raspberrypi.org/debian"; fi
          unset use_raspberrypi_repo
        fi
      fi
    fi
  else
    if [[ "${os_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      repo_url="${http_or_https}://archive.ubuntu.com/ubuntu"
    elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_url="${http_or_https}://deb.debian.org/debian"
      #if [[ "${architecture}" == 'armhf' ]]; then
      #  raspbian_repo_url="${http_or_https}://archive.raspbian.org/raspbian"
      #fi
    fi
  fi
}
get_repo_url

cleanup_archived_repos() {
  if [[ "${archived_repo}" == "true" ]]; then
    repo_patterns=( "deb.debian.org\\/debian ${os_codename}" "deb.debian.org\\/debian\\/ ${os_codename}" "ftp.*.debian.org\\/debian ${os_codename}" "ftp.*.debian.org\\/debian ${os_codename}" "ftp.*.debian.org\\/debian\\/ ${os_codename}" "security.debian.org ${os_codename}" "security.debian.org\\/ ${os_codename}" "security.debian.org\\/debian-security ${os_codename}" "security.debian.org\\/debian-security\\/ ${os_codename}" "ftp.debian.org\\/debian ${os_codename}" "ftp.debian.org\\/debian\\/ ${os_codename}" "http.debian.net\\/debian ${os_codename}" "http.debian.net\\/debian\\/ ${os_codename}" "\\*.archive.ubuntu.com\\/ubuntu ${os_codename}" "\\*.archive.ubuntu.com\\/ubuntu\\/ ${os_codename}" "archive.ubuntu.com\\/ubuntu ${os_codename}" "archive.ubuntu.com\\/ubuntu\\/ ${os_codename}" "security.ubuntu.com\\/ubuntu ${os_codename}" "security.ubuntu.com\\/ubuntu\\/ ${os_codename}" "archive.raspbian.org\\/raspbian ${os_codename}" "archive.raspbian.org\\/raspbian\\/ ${os_codename}" "archive.raspberrypi.org\\/raspbian ${os_codename}" "archive.raspberrypi.org\\/raspbian\\/ ${os_codename}" "httpredir.debian.org\\/debian ${os_codename}" "httpredir.debian.org\\/debian\\/ ${os_codename}" )
    # Handle .list files
    while read -r list_file; do
      for pattern in "${repo_patterns[@]}"; do
        sed -Ei "/^#*${pattern}/!s|^(${pattern})|#\1|g" "${list_file}"
      done
    done < <(find /etc/apt/ -type f -name "*.list")
    while read -r sources_file; do
      for pattern in "${repo_patterns[@]}"; do
        entry_block_start_line="$(awk '!/^#/ && /Types:/ { types_line=NR } /'"${pattern}"'/ && !/^#/ && !seen[types_line]++ { print types_line }' "${sources_file}" | head -n1)"
        entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "${sources_file}")"
        if [[ -n "${entry_block_start_line}" && -n "${entry_block_end_line}" ]]; then
          sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${sources_file}" &>/dev/null
        fi
      done
    done < <(find /etc/apt/sources.list.d/ -type f -name "*.sources")
  fi
}
cleanup_archived_repos

unset_add_repositories_variables(){
  unset repo_key_name
  unset repo_url_arguments
  unset repo_codename_argument
  unset repo_component
  unset signed_by_value_repo_key
  unset repo_arch_value
  unset add_repositories_source_list_override
  if [[ "${os_id}" == "raspbian" ]]; then get_distro; fi
}

unset_section_variables() {
  unset section
  unset section_types
  unset section_components
  unset section_suites
  unset section_url
  unset section_enabled
}

# deb822 helper: every requested component must be listed (order/extra components do not matter).
repo_components_in_list() {
  local available=" $1 " component
  for component in ${repo_component}; do
    [[ "${available}" == *" ${component} "* ]] || return 1
  done
  return 0
}

repo_already_present() {
  local component host
  host="$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g')"
  for component in ${repo_component}; do
    grep -sqE "^deb .*https?://${host}${repo_url_arguments}/? ${repo_codename}${repo_codename_argument} (.* )?${component}( |$)" /etc/apt/sources.list /etc/apt/sources.list.d/*.list 2> /dev/null || return 1
  done
  return 0
}

add_repositories() {
  # Check if repository is already added
  if repo_already_present || grep -sq "^deb .*http\?s\?://$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g')${repo_url_arguments}\?/\? ${repo_codename}${repo_codename_argument} ${repo_component}" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; then
    echo -e "$(date +%F-%T.%6N) | \"${repo_url}${repo_url_arguments} ${repo_codename}${repo_codename_argument} ${repo_component}\" was found, not adding to repository lists. $(grep -srIl "^deb .*http\?s\?://$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g')${repo_url_arguments}\?/\? ${repo_codename}${repo_codename_argument} ${repo_component}" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)..." &>> "${eus_dir}/logs/already-found-repository.log"
    unset_add_repositories_variables
    return  # Repository already added, exit function
  elif find /etc/apt/sources.list.d/ -name "*.sources" | grep -ioq /etc/apt; then
    repo_component_trimmed="${repo_component#"${repo_component%%[![:space:]]*}"}" # remove leading space
    while IFS= read -r repository_file; do
      last_line_repository_file="$(tail -n1 "${repository_file}")"
      while IFS= read -r line || [[ -n "${line}" ]]; do
        if [[ -z "${line}" || "${last_line_repository_file}" == "${line}" ]]; then
          if [[ -n "$section" ]]; then
            # Ignore commented-out lines so disabled blocks are not treated as enabled repositories.
            section="$(grep -v '^[[:space:]]*#' <<< "${section}")"
            if [[ -z "${section//[[:space:]]/}" ]]; then unset section; continue; fi
            section_types="$(grep -oPm1 'Types: \K.*' <<< "$section")"
            section_url="$(grep -oPm1 'URIs: \K.*' <<< "$section" | grep -i "http\?s\?://$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g')${repo_url_arguments}\?/\?")"
            section_suites="$(grep -oPm1 'Suites: \K.*' <<< "$section")"
            section_components="$(grep -oPm1 'Components: \K.*' <<< "$section")"
            section_enabled="$(grep -oPm1 'Enabled: \K.*' <<< "$section")"
            if [[ -z "${section_enabled}" ]]; then section_enabled="yes"; fi
            if [[ -n "${section_url}" && "${section_enabled}" == 'yes' && "${section_types}" == *"deb"* && " ${section_suites} " == *" ${repo_codename}${repo_codename_argument} "* ]] && repo_components_in_list "${section_components}"; then
              echo -e "$(date +%F-%T.%6N) | URIs: $section_url Types: $section_types Suites: $section_suites Components: $section_components was found, not adding to repository lists..." &>> "${eus_dir}/logs/already-found-repository.log"
              unset_add_repositories_variables
              unset_section_variables
              return
            fi
            unset_section_variables
          fi
        else
          section+="${line}"$'\n'
        fi
      done < "${repository_file}"
    done < <(find /etc/apt/sources.list.d/ -name "*.sources" | grep -i /etc/apt)
  fi
  # Override the source list
  if [[ -n "${add_repositories_source_list_override}" ]]; then
    add_repositories_source_list="/etc/apt/sources.list.d/${add_repositories_source_list_override}.${source_file_format}"
  else
    add_repositories_source_list="/etc/apt/sources.list.d/glennr-install-script.${source_file_format}"
  fi
  # Add repository key if required
  if [[ "${apt_key_deprecated}" == 'true' && -n "${repo_key}" && -n "${repo_key_name}" ]]; then
    eus_directory_location="/tmp/EUS"
    eus_create_directories "apt"
    if gpg --no-default-keyring --keyring "/etc/apt/keyrings/${repo_key_name}.gpg" --keyserver hkp://keyserver.ubuntu.com:80 --recv-keys "${repo_key}" &> /tmp/EUS/apt/repository-key.log; then
      signed_by_value_repo_key="signed-by=/etc/apt/keyrings/${repo_key_name}.gpg"
      repository_key_location="/etc/apt/keyrings/${repo_key_name}.gpg"; check_repository_key_permissions
    else
      abort_reason="Failed to add repository key ${repo_key} (${repo_key_name}.gpg)."
      abort
    fi
  fi
  # Handle Debian versions
  if [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) && "$(command -v jq)" ]]; then
    os_version_number="$(lsb_release -rs | tr '[:upper:]' '[:lower:]' | cut -d'.' -f1)"
    check_debian_version="${os_version_number}"
    if echo "${repo_url}" | grep -ioq "archive.debian"; then 
      check_debian_version="${os_version_number}-archive"
    elif echo "${repo_url_arguments}" | grep -ioq "security.debian"; then 
      check_debian_version="${os_version_number}-security"
    fi
    if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/debian-release?version=${check_debian_version}" 2> /dev/null | jq -r '.expired' 2> /dev/null)" == 'true' ]]; then 
      if [[ "${use_deb822_format}" == 'true' ]]; then
        deb822_trusted="\nTrusted: yes"
      else
        signed_by_value_repo_key+=" trusted=yes"
      fi
    fi
  fi
  # Prepare repository entry
  if [[ -n "${signed_by_value_repo_key}" && -n "${repo_arch_value}" ]]; then
    local brackets="[${signed_by_value_repo_key}${repo_arch_value}] "
  else
    local brackets=""
  fi
  # Attempt to find the repository signing key for Debian/Ubuntu.
  if [[ -z "${signed_by_value_repo_key}" && "${use_deb822_format}" == 'true' ]] && echo "${repo_url}" | grep -ioq "ports.ubuntu\\|archive.ubuntu\\|security.ubuntu\\|deb.debian"; then
    signed_by_value_repo_key_find="$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g' -e 's/\/.*//g' -e 's/\.com//g' -e 's/\./-/g' -e 's/\./-/g' -e 's/deb-debian/archive-debian/g' -e 's/security-ubuntu/archive-ubuntu/g' -e 's/ports-ubuntu/archive-ubuntu/g' -e 's/old-releases/archive-ubuntu/g' | awk -F'-' '{print $2 "-" $1}')"
    if [[ -n "${signed_by_value_repo_key_find}" ]]; then
      if [[ "${repo_codename_argument//-/}" == "security" ]]; then signed_by_value_repo_security="${repo_codename_argument}"; else unset signed_by_value_repo_security; fi
      if [[ "${os_id}" == "debian" ]]; then
        if [[ "${signed_by_value_repo_security//-/}" == "security" ]]; then
          signed_by_value_repo_key="signed-by=$(find /usr/share/keyrings/ /etc/apt/keyrings/ -name "${signed_by_value_repo_key_find}-${repo_codename}${signed_by_value_repo_security}*" | sed '/removed/d' | head -n1)"
        else
          signed_by_value_repo_key="signed-by=$(find /usr/share/keyrings/ /etc/apt/keyrings/ -name "${signed_by_value_repo_key_find}-${repo_codename}*" ! -name "*security*" | sed '/removed/d' | head -n1)"
        fi
      else
        signed_by_value_repo_key="signed-by=$(find /usr/share/keyrings/ /etc/apt/keyrings/ -name "${signed_by_value_repo_key_find}*" | sed '/removed/d' | head -n1)"
      fi
    fi
  fi
  # Determine format
  if [[ "${use_deb822_format}" == 'true' ]]; then
    repo_component_trimmed="${repo_component#"${repo_component%%[![:space:]]*}"}" # remove leading space
    repo_entry="Types: deb\nURIs: ${repo_url}${repo_url_arguments}\nSuites: ${repo_codename}${repo_codename_argument}\nComponents: ${repo_component_trimmed}"
    if [[ -n "${signed_by_value_repo_key}" ]]; then repo_entry+="\nSigned-By: ${signed_by_value_repo_key/signed-by=/}"; fi
    if [[ -n "${repo_arch_value}" ]]; then repo_entry+="\nArchitectures: ${repo_arch_value//arch=/}"; fi
    if [[ -n "${deb822_trusted}" ]]; then repo_entry+="${deb822_trusted}"; fi
    repo_entry+="\n"
  else
    repo_entry="deb ${brackets}${repo_url}${repo_url_arguments} ${repo_codename}${repo_codename_argument} ${repo_component}"
  fi
  # Add repository to sources list
  # deb822: the file must end with a blank line, otherwise the new stanza gets merged into the previous one.
  if [[ "${use_deb822_format}" == 'true' && -s "${add_repositories_source_list}" ]]; then
    if [[ -n "$(tail -c1 "${add_repositories_source_list}")" ]]; then echo >> "${add_repositories_source_list}"; fi
    if [[ -n "$(tail -n1 "${add_repositories_source_list}" | tr -d '[:space:]')" ]]; then echo >> "${add_repositories_source_list}"; fi
  fi
  if echo -e "${repo_entry}" >> "${add_repositories_source_list}"; then
    echo -e "$(date +%F-%T.%6N) | Successfully added \"${repo_entry}\" to ${add_repositories_source_list}!" &>> "${eus_dir}/logs/added-repository.log"
  else
    abort_reason="Failed to add repository."
    abort
  fi
  # Handle HTTP repositories
  if [[ "${add_repositories_http_or_https}" == 'http' ]]; then
    eus_create_directories "repositories"
    while read -r https_repo_needs_http_file; do
      if [[ -d "${eus_dir}/repositories" ]]; then 
        cp "${https_repo_needs_http_file}" "${eus_dir}/repositories/$(basename "${https_repo_needs_http_file}")" &>> "${eus_dir}/logs/https-repo-needs-http.log"
        copied_source_files="true"
      fi
      sed -i '/https/{s/^/#/}' "${https_repo_needs_http_file}" &>> "${eus_dir}/logs/https-repo-needs-http.log"
      sed -i 's/##/#/g' "${https_repo_needs_http_file}" &>> "${eus_dir}/logs/https-repo-needs-http.log"
    done < <(grep -sril "^deb https*://$(echo "${repo_url}" | sed -e 's/https\:\/\///g' -e 's/http\:\/\///g') ${repo_codename}${repo_codename_argument} ${repo_component}" /etc/apt/sources.list /etc/apt/sources.list.d/*)
  fi 
  # Clean up unset variables
  unset_add_repositories_variables
  # Check if OS codename changed and reset variables
  if [[ "${os_codename_changed}" == 'true' ]]; then 
    unset os_codename_changed
    get_distro
    get_repo_url
  else
    if [[ "${os_id}" == "raspbian" ]]; then get_distro; fi
  fi
}

# Check if system runs Unifi OS
if "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  unifi_core_system="true"
  unifi_core_glennr_api="&host=uos&codename=${os_codename}&architecture=$("$(which dpkg)" --print-architecture)"
  if command -v uos >/dev/null 2>&1 && uos runnable --help >/dev/null 2>&1; then unifi_core_runnable_system="true"; fi
  if grep -sq unifi-native /mnt/.rofs/var/lib/dpkg/status; then unifi_native_system="true"; unifi_core_glennr_api="&host=uos-native&codename=${os_codename}&architecture=$("$(which dpkg)" --print-architecture)"; fi
  if [[ -f /proc/ubnthal/system.info ]]; then if grep -iq "shortname" /proc/ubnthal/system.info; then unifi_core_device="$(grep "shortname" /proc/ubnthal/system.info | sed 's/shortname=//g')"; fi; fi
  if [[ -f /etc/motd && -s /etc/motd && -z "${unifi_core_device}" ]]; then unifi_core_device="$(grep -io "welcome.*" /etc/motd | sed -e 's/Welcome //g' -e 's/to //g' -e 's/the //g' -e 's/!//g')"; fi
  if [[ -f /usr/lib/version && -s /usr/lib/version && -z "${unifi_core_device}" ]]; then unifi_core_device="$(cut -d'.' -f1 /usr/lib/version)"; fi
  if [[ -z "${unifi_core_device}" ]]; then unifi_core_device='Unknown device'; fi
  if [[ "$(curl -s http://localhost:11081/api/cloud/status | jq '.enabled')" == 'true' ]]; then unifi_core_remote_access="true"; fi
fi

get_unifi_application_status() {
  if [[ "${unifi_core_system}" == 'true' ]]; then
    if [[ -n "$(command -v jq)" ]]; then
      application_up="$(curl --silent --insecure "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta.server_running' 2> /dev/null)"
      if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta.server_running' 2> /dev/null)"; noproxy_curl_argument_used="true"; fi
    else
      application_up="$(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | grep -o '"server_running":[^,]*' | awk -F ':' '{print $2}')"
      if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | grep -o '"server_running":[^,]*' | awk -F ':' '{print $2}')"; noproxy_curl_argument_used="true"; fi
    fi
  else
    if [[ -n "$(command -v jq)" ]]; then
      application_up="$(curl --silent --insecure "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta.up' 2> /dev/null)"
      if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta.up' 2> /dev/null)"; noproxy_curl_argument_used="true"; fi
    else
      application_up="$(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | grep -o '"up":[^,]*' | awk -F ':' '{print $2}')"
      if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | grep -o '"up":[^,]*' | awk -F ':' '{print $2}')"; noproxy_curl_argument_used="true"; fi
    fi
  fi
}

get_uos_server_status() {
  local host="${1:-localhost}"  # default to localhost if no arg is passed
  local url="https://${host}:${uos_server_web_port}/api/system"
  if [[ -n "$(command -v jq)" ]]; then
    application_up="$(curl --silent --insecure "${url}" | jq -r ''.deviceState // .isSetup'' 2> /dev/null)"
    if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${url}" | jq -r ''.deviceState // .isSetup'' 2> /dev/null)"; fi
  else
    application_up="$(curl --silent --insecure --connect-timeout 1 "${url}" | grep -oE '"(deviceState|isSetup)":[^,]*' | awk -F ':' '{print $2}')"
    if [[ -z "${application_up}" ]]; then application_up="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${url}" | grep -oE '"(deviceState|isSetup)":[^,]*' | awk -F ':' '{print $2}')"; fi
  fi
  if [[ -n "${application_up}" ]]; then application_up="true"; fi
}

get_unifi_api_ports() {
  if [[ "${unifi_core_system}" == 'true' ]]; then
    dmport="8081"
    status_api_protocol="http"
  else
    if grep -sioq "^unifi.https.port" "/usr/lib/unifi/data/system.properties"; then dmport="$(awk '/^unifi.https.port/' /usr/lib/unifi/data/system.properties | cut -d'=' -f2)"; else dmport="8443"; fi
    status_api_protocol="https"
  fi
}
get_unifi_api_ports

if [[ "${unifi_native_system}" != 'true' ]] && "$(which dpkg)" -l unifi-native 2> /dev/null; then
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Removing the UniFi Network Native Application..."
  if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge unifi-native &>> "${eus_dir}/logs/unifi-native-uninstall.log"; then
    echo -e "${GREEN}#${RESET} Successfully purged the UniFi Network Native Application! \\n"
  else
    if "$(which dpkg)" --remove --force-remove-reinstreq unifi-native &>> "${eus_dir}/logs/unifi-native-uninstall.log"; then
      echo -e "${GREEN}#${RESET} Successfully force removed the UniFi Network Native Application! \\n"
    else
      abort_reason="Failed to purge the UniFi Network Native Application from a non-native device."
      abort
    fi
  fi
fi

if ! grep -iq '^127.0.0.1.*localhost' /etc/hosts; then
  if [[ "${script_option_debug}" != 'true' ]]; then clear; fi
  header_red
  echo -e "${GRAY_R}#${RESET} '127.0.0.1   localhost' does not exist in your /etc/hosts file."
  echo -e "${GRAY_R}#${RESET} You will most likely see application startup issues if it doesn't exist..\\n\\n"
  while true; do
    read -rp $'\033[39m#\033[0m Do you want to add "127.0.0.1   localhost" to your /etc/hosts file? (Y/n) ' yes_no
    case "$yes_no" in
        [Yy]*|"")
            echo -e "${GRAY_R}----${RESET}\\n"
            echo -e "${GRAY_R}#${RESET} Adding '127.0.0.1       localhost' to /etc/hosts"
            sed  -i '1i # ------------------------------' /etc/hosts
            sed  -i '1i 127.0.0.1       localhost' /etc/hosts
            sed  -i '1i # Added by GlennR EUS script' /etc/hosts && echo -e "${GRAY_R}#${RESET} Done..\\n\\n"
            sleep 3
            break;;
        [Nn]*)
            break;;
        *)
            echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"
            sleep 3;;
    esac
  done
fi

check_and_add_to_path() {
  local directory="$1"
  if ! echo "${PATH}" | grep -qE "(^|:)$directory(:|$)"; then
    export PATH="$directory:$PATH"
    echo "$(date +%F-%T.%6N) | Added $directory to PATH" &>> "${eus_dir}/logs/path.log"
  fi
}
check_and_add_to_path "/usr/local/sbin"
check_and_add_to_path "/usr/sbin"
check_and_add_to_path "/sbin"

if ! [[ -d /etc/apt/sources.list.d ]]; then
  mkdir -p /etc/apt/sources.list.d
fi

get_apt_options() {
  if [[ "${remove_apt_options}" == "true" ]]; then get_apt_option_arguments="false"; unset apt_options; fi
  if [[ "${get_apt_option_arguments}" != "false" ]]; then
    if [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" -gt "1" ]] || [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" == "1" && "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f2)" -ge "1" ]]; then if ! grep -q "allow-change-held-packages" /tmp/EUS/apt_option &> /dev/null; then echo "--allow-change-held-packages" &>> /tmp/EUS/apt_option; fi; fi
    if [[ "${add_apt_option_no_install_recommends}" == "true" ]]; then if ! grep -q "--no-install-recommends" /tmp/EUS/apt_option &> /dev/null; then echo "--no-install-recommends" &>> /tmp/EUS/apt_option; fi; fi
    if [[ -f /tmp/EUS/apt_option && -s /tmp/EUS/apt_option ]]; then IFS=" " read -r -a apt_options <<< "$(tr '\r\n' ' ' < /tmp/EUS/apt_option)"; rm --force /tmp/EUS/apt_option &> /dev/null; fi
  fi
  if [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" -gt "1" ]] || [[ "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f1)" == "1" && "$("$(which dpkg)" -l apt | grep ^"ii" | awk '{print $2,$3}' | awk '{print $2}' | cut -d'.' -f2)" -ge "2" ]]; then if ! grep -q "allow-downgrades" /tmp/EUS/apt_downgrade_option &> /dev/null; then echo "--allow-downgrades" &>> /tmp/EUS/apt_downgrade_option; fi; fi
  if [[ -f /tmp/EUS/apt_downgrade_option && -s /tmp/EUS/apt_downgrade_option ]]; then IFS=" " read -r -a apt_downgrade_option <<< "$(tr '\r\n' ' ' < /tmp/EUS/apt_downgrade_option)"; rm --force /tmp/EUS/apt_downgrade_option &> /dev/null; fi
  unset get_apt_option_arguments
  unset remove_apt_options
  unset add_apt_option_no_install_recommends
}
get_apt_options

# Set options for 32-bit or amrhf systems.
if [[ "$(getconf LONG_BIT)" == '32' ]] || [[ "${architecture}" == 'armhf' ]] || [[ "${limited_functionality}" == 'true' ]] || [[ "$(grep -si "db.mongo.local" /usr/lib/unifi/data/system.properties | awk -F= '{print $2}')" == 'false' ]]; then
  mongodb_upgrade_supported="false"
else
  mongodb_upgrade_supported="true"
fi

update_script() {
  check_apt_listbugs
  header_red
  echo -e "${GRAY_R}#${RESET} You're currently running script version ${local_version} while ${online_version} is the latest!"
  echo -e "${GRAY_R}#${RESET} Downloading and executing version ${online_version} of the script...\\n\\n"
  echo -e "$(date +%F-%T.%6N) | Updating script \"${script_name}\" from version \"${local_version}\" to \"${online_version}\"..." &>> "${eus_dir}/logs/script-update.log"
  sleep 2
  if [[ -n "$(command -v jq)" ]]; then
    online_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | jq -r '.checksums.sha256sum' 2> /dev/null | sed '/null/d')"
  else
    online_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | grep -oP '"sha256sum"\s*:\s*"\K[^"]+')"
  fi
  if curl "${curl_argument[@]}" -o "${script_location}.tmp" https://get.glennr.nl/unifi/update/unifi-update.sh; then
    if [[ -n "${online_sha256sum}" && -n "$(command -v sha256sum)" ]]; then
      local_checksum="$(sha256sum "${script_location}.tmp" 2> /dev/null | awk '{print $1}')"
      if [[ "${local_checksum}" != "${online_sha256sum}" ]]; then
        for attempt in {1..5}; do
          if [[ -n "$(command -v jq)" ]]; then
            online_sha256sum_latest="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | jq -r '.checksums.sha256sum' 2> /dev/null | sed '/null/d')"
          else
            online_sha256sum_latest="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | grep -oP '"sha256sum"\s*:\s*"\K[^"]+')"
          fi
          if [[ -n "${online_sha256sum_latest}" ]]; then
            online_sha256sum="${online_sha256sum_latest}"
            unset online_sha256sum_latest
          fi
          local_checksum="$(sha256sum "${script_location}.tmp" 2> /dev/null | awk '{print $1}')"
          if [[ "${local_checksum}" == "${online_sha256sum}" ]]; then
            echo -e "$(date +%F-%T.%6N) | Successfully updated script \"${script_name}\" from version \"${local_version}\" to \"${online_version}\"!" &>> "${eus_dir}/logs/script-update.log"
            chmod +x "${script_location}.tmp" 2> /dev/null || true
            eus_lock_cleanup
            mv -f "${script_location}.tmp" "${script_location}" || {
              echo -e "$(date +%F-%T.%6N) | Failed to replace ${script_location} with ${script_location}.tmp" &>> "${eus_dir}/logs/script-update.log"
              abort_reason="Failed to replace the script after successful checksum verification."
              abort
            }
            # shellcheck disable=SC2068
            exec bash "${script_location}" ${script_options[@]}
          else
            echo -e "$(date +%F-%T.%6N) | Local script file SHA256 is \"${local_checksum}\" while it should be \"${online_sha256sum}\" (attempt ${attempt}/5)..." &>> "${eus_dir}/logs/script-update.log"
            echo -e "${RED}#${RESET} Checksum mismatch (attempt ${attempt}/5), retrying download..."
            sleep 5
            curl "${curl_argument[@]}" -o "${script_location}.tmp" https://get.glennr.nl/unifi/update/unifi-update.sh
          fi
        done
        abort_reason="Failed to update the script, checksum mismatch"
        abort
      else
        echo -e "$(date +%F-%T.%6N) | Successfully updated script \"${script_name}\" from version \"${local_version}\" to \"${online_version}\"!" &>> "${eus_dir}/logs/script-update.log"
        chmod +x "${script_location}.tmp" 2> /dev/null || true
        eus_lock_cleanup
        mv -f "${script_location}.tmp" "${script_location}" || {
          echo -e "$(date +%F-%T.%6N) | Failed to replace ${script_location} with ${script_location}.tmp" &>> "${eus_dir}/logs/script-update.log"
          abort_reason="Failed to replace the script after successful checksum verification."
          abort
        }
        # shellcheck disable=SC2068
        exec bash "${script_location}" ${script_options[@]}
      fi
    else
      if [[ -z "${online_sha256sum}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Variable \"online_sha256sum\" is empty..." &>> "${eus_dir}/logs/script-update.log"
      elif [[ -z "$(command -v sha256sum)" ]]; then
        echo -e "$(date +%F-%T.%6N) | Unknown command \"sha256sum\"..." &>> "${eus_dir}/logs/script-update.log"
      fi
      rm --force unifi-update.sh 2> /dev/null
      eus_lock_cleanup
      # shellcheck disable=SC2068
      curl "${curl_argument[@]}" --remote-name https://get.glennr.nl/unifi/update/unifi-update.sh && exec bash unifi-update.sh ${script_options[@]}
      eus_exit 1
    fi
  fi
}

script_version_check() {
  local online_version
  local_version="$(grep -im1 "# Script Version" "${script_location}" | awk -F'|' '{gsub(/[[:space:]]/, "", $2); print $2}')"
  if [[ -n "$(command -v jq)" ]]; then
    online_version="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | jq -r '."latest-script-version"' 2> /dev/null)"
  else
    online_version="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-script-version?script=unifi-update&api_version=2" 2> /dev/null | grep -oP '(?<="latest-script-version":")[0-9.]+')"
  fi
  IFS='.' read -r -a local_parts <<< "${local_version}"
  IFS='.' read -r -a online_parts <<< "${online_version}"
  local max_length=$(( ${#local_parts[@]} > ${#online_parts[@]} ? ${#local_parts[@]} : ${#online_parts[@]} ))
  for ((i = 0; i < max_length; i++)); do
    local local_segment="${local_parts[$i]:-0}"
    local online_segment="${online_parts[$i]:-0}"
    if (( local_segment < online_segment )); then
      update_script
      return
    elif (( local_segment > online_segment )); then
      return
    fi
  done
}
if [[ "$(command -v curl)" ]]; then script_version_check; fi

# Remove dummy unifi-beta, unifi-rapid and unifi-alpha packages
unifi_dummy_packages=("unifi-beta" "unifi-rapid" "unifi-alpha")
for unifi_dummy_package in "${unifi_dummy_packages[@]}"; do
  if "$(which dpkg)" -l | awk '{print $2}' | grep -wq "${unifi_dummy_package}"; then
    if [[ "${unifi_dummy_header_message}" != 'true' ]]; then header; unifi_dummy_header_message="true"; fi
    echo -e "${GRAY_R}#${RESET} Removing dummy package ${unifi_dummy_package}..."
    if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "${unifi_dummy_package}" &>> "${eus_dir}/logs/unifi-legacy-dummy-packages.log"; then
      echo -e "${GREEN}#${RESET} Successfully removed dummy package ${unifi_dummy_package}! \\n"
    else
      echo -e "${RED}#${RESET} Failed to remove dummy package ${unifi_dummy_package}... \\n"
    fi
  fi
done

# Check if UniFi or UniFi OS Server is already installed.
if ! "$(which dpkg)" -l unifi 2>/dev/null | awk '{print $1}' | grep -iqE "^ii|^hi" && ! systemctl list-unit-files uosserver.service 2>/dev/null | grep -q 'enabled\|disabled'; then
  header_red
  echo -e "${GRAY_R}#${RESET} The UniFi Network Application or UniFi OS Server is not installed on your system or is in a broken state!"
  if [[ "${script_option_skip}" != 'true' ]]; then read -rp $'\033[39m#\033[0m Do you want to run the Easy Installation Script? (Y/n) ' yes_no; fi
  case "$yes_no" in
      [Nn]*) check_apt_listbugs; eus_exit 0;;
      *) check_apt_listbugs; curl "${curl_argument[@]}" --remote-name https://get.glennr.nl/unifi/install/install_latest/unifi-latest.sh && bash unifi-latest.sh; eus_exit 0;;
  esac
fi

if [[ "$(command -v jq)" ]]; then latest_application_release_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?status" 2> /dev/null | jq -r '.availability' 2> /dev/null)"; else latest_application_release_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?status" 2> /dev/null | grep -oP '(?<="availability":")[^"]+')"; fi
if [[ "${latest_application_release_api_status}" == "OK" ]]; then
  if [[ -n "$(command -v jq)" ]]; then latest_net_release_candidate="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest-release-candidate" 2> /dev/null | jq -r '.latest_release_candidate' 2> /dev/null)"; else latest_net_release_candidate="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest-release-candidate" 2> /dev/null | sed -n 's/.*"latest_release_candidate":"\([^"]*\)".*/\1/p')"; fi
  if [[ -n "$(command -v jq)" ]]; then latest_net_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest" 2> /dev/null | jq -r '.latest_release' 2> /dev/null)"; else latest_net_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=latest" 2> /dev/null | sed -n 's/.*"latest_release":"\([^"]*\)".*/\1/p')"; fi
  if [[ -n "$(command -v jq)" ]]; then latest_uos_server_release_candidate="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest-release-candidate" 2> /dev/null | jq -r '.latest_release_candidate' 2> /dev/null)"; else latest_uos_server_release_candidate="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest-release-candidate" 2> /dev/null | sed -n 's/.*"latest_release_candidate":"\([^"]*\)".*/\1/p')"; fi
  if [[ -n "$(command -v jq)" ]]; then latest_uos_server_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest" 2> /dev/null | jq -r '.latest_release' 2> /dev/null)"; else latest_uos_server_release="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=unifi-os-server&version=latest" 2> /dev/null | sed -n 's/.*"latest_release":"\([^"]*\)".*/\1/p')"; fi
else
  latest_net_release="10.4.57"
  latest_uos_server_release="5.1.15"
fi

if [[ "${latest_net_release_candidate}" == "${latest_net_release}" ]]; then
  network_release_candidate="false"
else
  network_release_candidate="true"
fi

#if [[ "${latest_uos_server_release_candidate}" == "${latest_uos_server_release}" ]]; then
#  uosserver_release_candidate="false"
#else
#  uosserver_release_candidate="true"
#fi

# UniFi Core Setups if no RC channel is available
if [[ "${unifi_core_system}" == 'true' && "${network_release_candidate}" == 'true' ]]; then
  if ! grep -siq release-candidate /etc/apt/sources.list.d/ubiquiti.list /data/unifi-core/config/firmware.yaml; then
    console_has_no_rc="true"
    network_release_candidate='false'
  fi
fi 

release_wanted() {
  set_stage() {
    release_stage="$1"
    release_stage_friendly="$2"
    echo -e "${GRAY_R}#${RESET} Release Stage set to | ${release_stage_friendly}."
    sleep 3
  }
  if [[ "${network_release_candidate}" != 'true' ]]; then
    header
    if [[ "${console_has_no_rc}" == 'true' ]]; then
      if [[ "${unifi_core_remote_access}" == 'true' ]]; then
        echo -e "${GRAY_R}#${RESET} Your account does not have access to the RC channel. Enable access at ui.com/beta..."
      else
        echo -e "${GRAY_R}#${RESET} Remote Access is required to access the RC channel. Enable it in UniFi OS Settings..."
      fi
    else
      echo -e "${GRAY_R}#${RESET} There are currently no Release Candidates."
    fi
    set_stage "S" "Stable"
    return
  fi
  while true; do
    header
    echo -e "${GRAY_R}#${RESET} What release stage do you want to upgrade to?\n"
    echo -e " [   ${WHITE_R}1${RESET}   ]  |  Stable (default)"
    echo -e " [   ${WHITE_R}2${RESET}   ]  |  Release Candidate\n"
    read -rp $'Your choice | \033[39m' choice
    case "$choice" in
      1*|"")
        if [[ "${unifi}" == "${latest_net_release}" ]]; then
          header_red
          echo -e "${GRAY_R}#${RESET} There are currently no newer Stable Releases."
          set_stage "RC" "Release Candidate"
        else
          header
          set_stage "S" "Stable"
        fi
        return;;
      2*)
        header
        set_stage "RC" "Release Candidate"
        return;;
      *)
        header_red
        echo -e "\n${RED}#${RESET} Invalid input, please answer with a number...\n"
        sleep 3;;
    esac
  done
}

broken_packages_check() {
  local broken_packages
  if [[ -d "/tmp/EUS/apt/" ]]; then apt-get check &> /tmp/EUS/apt/apt-check.log; fi
  broken_packages="$(apt-get check 2>&1 | grep -iV "you might" | grep -i "Broken" | awk '{print $2}')"
  if [[ -n "${broken_packages}" ]] || tail -n5 "${eus_dir}/logs/"* | grep -iq "Try 'sudo apt --fix-broken install' with no packages\\|Try 'apt --fix-broken install' with no packages"; then
    echo -e "${GRAY_R}#${RESET} Broken packages found: ${broken_packages}. Attempting to fix..." | tee -a "${eus_dir}/logs/broken-packages.log"
    if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install --fix-broken &>> "${eus_dir}/logs/broken-packages.log"; then
      echo -e "${GREEN}#${RESET} Successfully fixed the broken packages! \\n" | tee -a "${eus_dir}/logs/broken-packages.log"
    else
      echo -e "${RED}#${RESET} Failed to fix the broken packages! \\n" | tee -a "${eus_dir}/logs/broken-packages.log"
    fi
    while read -r log_file; do
      sed -i 's/--fix-broken install/--fix-broken install (completed)/g' "${log_file}" &> /dev/null
    done < <(find "${eus_dir}/logs/" -maxdepth 1 -type f ! -name "apt-check.log" -print0 | xargs -0 grep -Eil "Try 'sudo apt --fix-broken install' with no packages|Try 'apt --fix-broken install' with no packages")
  fi
}

mongo_command() {
  mongo_command_server_version="$("$(which dpkg)" -l | grep "^ii\\|^hi" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')"
  if "$(which dpkg)" -l mongodb-mongosh-shared-openssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${mongo_command_server_version::2}" -ge "40" ]]; then
    mongocommand="mongosh"
    mongoprefix="EJSON.stringify( "
    mongosuffix=".toArray() )"
  elif "$(which dpkg)" -l mongodb-mongosh-shared-openssl11 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${mongo_command_server_version::2}" -ge "40" ]]; then
    mongocommand="mongosh"
    mongoprefix="EJSON.stringify( "
    mongosuffix=".toArray() )"
  elif "$(which dpkg)" -l mongodb-mongosh 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${mongo_command_server_version::2}" -ge "40" ]]; then
    mongocommand="mongosh"
    mongoprefix="EJSON.stringify( "
    mongosuffix=".toArray() )"
  elif "$(which dpkg)" -l mongosh 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${mongo_command_server_version::2}" -ge "40" ]]; then
    mongocommand="mongosh"
    mongoprefix="EJSON.stringify( "
    mongosuffix=".toArray() )"
  else
    mongocommand="mongo"
    mongoprefix="JSON.stringify( "
    #mongosuffix=".forEach(printjson) )"
    mongosuffix=".toArray() )"
  fi
}

prevent_mongodb_org_server_install() {
  if ! [[ -e "/etc/apt/preferences.d/eus_prevent_install_mongodb-org-server" ]]; then
    tee /etc/apt/preferences.d/eus_prevent_install_mongodb-org-server &>/dev/null << EOF
Package: mongodb-org-server
Pin: release *
Pin-Priority: -1
EOF
  fi
}

cleanup_multiple_default_lan_networks_js_script() {
  if [[ "${mongo_command_server_version::2}" -ge "40" ]]; then documents_variable="countDocuments"; else documents_variable="count"; fi
  eus_tmp_directory_check
  tee "${eus_tmp_directory_location}/${mongo_oldIdStr}.js" &>/dev/null <<EOF
// Define the old and new IDs
const oldIdStr = "${mongo_oldIdStr}"; // Old ID to replace
const newIdStr = "${mongo_newIdStr}"; // New ID to use

// Function to update a collection for fields only if they exist with verification
function updateFieldIfExists(collectionName, field, oldValue, newValue) {
    let collection = db.getCollection(collectionName);

    // Check for documents with the old value for the specified field
    let filterCondition = { [field]: oldValue };

    print(\`Checking for documents in \${collectionName} matching: \${JSON.stringify(filterCondition)}\`);

    // Perform the update for the specified field only if it exists
    let result = collection.updateMany(
        filterCondition,
        { \$set: { [field]: newValue } }
    );

    // Print the result of the update operation
    print(\`Updated \${result.modifiedCount} documents in \${collectionName} for field \${field}.\`);

    // Verify that the old ID has been removed
    let verificationCountOld = collection.${documents_variable}({ [field]: oldValue });
    let verificationCountNew = collection.${documents_variable}({ [field]: newValue });
    print(\`Verification in \${collectionName} for field \${field}: Found \${verificationCountOld} documents with old ID and \${verificationCountNew} documents with new ID.\`);
}

// Function to update nested fields within port_overrides with verification
function updateNestedFieldInPortOverrides(collectionName, field, oldValue, newValue) {
    let collection = db.getCollection(collectionName);

    // Only update if port_overrides exists and the field matches the old ID
    let result = collection.updateMany(
        {
            "port_overrides": { \$exists: true, \$ne: [] },
            [\`port_overrides.\${field}\`]: oldValue
        },
        { \$set: { [\`port_overrides.\$[elem].\${field}\`]: newValue } },
        { arrayFilters: [{ "elem.native_networkconf_id": oldIdStr }] } // Ensure it targets the correct elements
    );

    print(\`Updated \${field} in port_overrides of \${collectionName}: \${result.modifiedCount} documents modified.\`);

    // Verification step
    let verificationCountOld = collection.${documents_variable}({
        "port_overrides": { \$exists: true, \$ne: [] },
        [\`port_overrides.\${field}\`]: oldValue
    });
    let verificationCountNew = collection.${documents_variable}({
        "port_overrides": { \$exists: true, \$ne: [] },
        [\`port_overrides.\${field}\`]: newValue
    });
    print(\`Verification in \${collectionName} for port_overrides.\${field}: Found \${verificationCountOld} documents with old ID and \${verificationCountNew} documents with new ID.\`);
}

// Update the 'portconf' collection for native_networkconf_id
function updatePortconfNativeId() {
    let collection = db.portconf; // Access the 'portconf' collection
    updateFieldIfExists('portconf', 'native_networkconf_id', oldIdStr, newIdStr);
}

// Update portconf
updatePortconfNativeId();

// Update the 'device' collection for specific fields with verification
updateFieldIfExists("device", "last_connection_network_id", oldIdStr, newIdStr);
updateFieldIfExists("device", "mgmt_network_id", oldIdStr, newIdStr); // Ensure mgmt_network_id is updated if it exists

// Update native_networkconf_id within port_overrides in 'device'
updateNestedFieldInPortOverrides("device", "native_networkconf_id", oldIdStr, newIdStr);

// Function to update excluded_networkconf_ids in the specified collection with verification
function updateExcludedIds(collectionName) {
    let collection = db.getCollection(collectionName);

    // First, remove the old ID from excluded_networkconf_ids if it exists
    let pullResult = collection.updateMany(
        { "excluded_networkconf_ids": oldIdStr },
        { \$pull: { excluded_networkconf_ids: oldIdStr } }
    );
    print(\`Removed old network ID from excluded_networkconf_ids in \${collectionName}: \${pullResult.modifiedCount} documents modified.\`);

    // Now, update the old ID to the new ID if it exists
    let updateResult = collection.updateMany(
        { "excluded_networkconf_ids": { \$exists: true, \$ne: [] } },
        { \$set: { "excluded_networkconf_ids.\$[elem]": newIdStr } },
        { arrayFilters: [{ "elem": oldIdStr }] } // Only target elements that are the old ID
    );
    print(\`Updated old network ID to new ID in excluded_networkconf_ids in \${collectionName}: \${updateResult.modifiedCount} documents modified.\`);

    // Verification step
    let verificationCountOld = collection.${documents_variable}({ "excluded_networkconf_ids": oldIdStr });
    let verificationCountNew = collection.${documents_variable}({ "excluded_networkconf_ids": newIdStr });
    print(\`Verification in \${collectionName} for excluded_networkconf_ids: Found \${verificationCountOld} documents with old ID and \${verificationCountNew} documents with new ID.\`);
}

// Update excluded_networkconf_ids in the 'setting' collection
updateExcludedIds("setting");

// Update excluded_networkconf_ids in the 'portconf' collection
updateExcludedIds("portconf");

// Handle excluded_networkconf_ids within port_overrides in the 'device' collection with verification
function updateExcludedIdsInDevice() {
    let collection = db.getCollection("device");

    // Only attempt to remove the old ID if it exists in port_overrides
    let pullResult = collection.updateMany(
        {
            "port_overrides": { \$exists: true, \$ne: [] },
            "port_overrides.excluded_networkconf_ids": oldIdStr
        },
        { \$pull: { "port_overrides.\$[].excluded_networkconf_ids": oldIdStr } }
    );
    print(\`Removed old network ID from port_overrides.excluded_networkconf_ids in device collection: \${pullResult.modifiedCount} documents modified.\`);

    // Check for existence of excluded_networkconf_ids and update if the old ID was removed successfully
    let checkResult = collection.findOne(
        {
            "port_overrides": { \$exists: true, \$ne: [] },
            "port_overrides.excluded_networkconf_ids": { \$exists: true, \$ne: [] }
        }
    );

    if (checkResult) {
        // Now, update the old ID to the new ID in port_overrides if it exists
        let updateResult = collection.updateMany(
            {
                "port_overrides.excluded_networkconf_ids": oldIdStr
            },
            { \$set: { "port_overrides.\$[].excluded_networkconf_ids.\$[elem]": newIdStr } },
            { arrayFilters: [{ "elem": oldIdStr }] } // Only target elements that are the old ID
        );
        print(\`Updated old network ID to new ID in port_overrides.excluded_networkconf_ids in device collection: \${updateResult.modifiedCount} documents modified.\`);

        // Verification step
        let verificationCountOld = collection.${documents_variable}({
            "port_overrides": { \$exists: true, \$ne: [] },
            "port_overrides.excluded_networkconf_ids": oldIdStr
        });
        let verificationCountNew = collection.${documents_variable}({
            "port_overrides": { \$exists: true, \$ne: [] },
            "port_overrides.excluded_networkconf_ids": newIdStr
        });
        print(\`Verification in device collection for port_overrides.excluded_networkconf_ids: Found \${verificationCountOld} documents with old ID and \${verificationCountNew} documents with new ID.\`);
    } else {
        print(\`No documents found with excluded_networkconf_ids in port_overrides for device collection.\`);
    }
}

// Call the function to update excluded_networkconf_ids in the device collection
updateExcludedIdsInDevice();

// Function to remove dns_filters entries for a specific network_id with verification
function removeDnsFiltersByNetworkId() {
    let collection = db.getCollection("setting");

    // Remove entries from dns_filters where network_id matches oldIdStr
    let result = collection.updateMany(
        {},
        { \$pull: { dns_filters: { network_id: oldIdStr } } }
    );

    print(\`Removed dns_filters entries with network_id \${oldIdStr} in setting: \${result.modifiedCount} documents modified.\`);

    // Verification step
    let verificationCount = collection.${documents_variable}({ "dns_filters.network_id": oldIdStr });
    print(\`Verification in setting: Found \${verificationCount} documents still containing the old network_id.\`);
}

// Call the function to remove dns_filters entries
removeDnsFiltersByNetworkId();

// Function to remove newIdStr from excluded_networkconf_ids only if it's also native
function removeNewIdFromExcludedIdsIfNative() {
    let collection = db.getCollection("device");

    // Log documents that currently have newIdStr in excluded_networkconf_ids and matching native_networkconf_id
    let documentsBefore = collection.find({
        "port_overrides": { \$exists: true, \$ne: [] },
        "port_overrides.excluded_networkconf_ids": newIdStr,
        "port_overrides.native_networkconf_id": newIdStr
    }).toArray();

    print(\`Documents before removal containing newIdStr and native: \${documentsBefore.length}\`);
    documentsBefore.forEach(doc => {
        print(\`Document ID: \${doc._id}, Excluded IDs: \${JSON.stringify(doc.port_overrides)}\`);
    });

    // Remove newIdStr from excluded_networkconf_ids where it appears and matches the native_networkconf_id
    let result = collection.updateMany(
        {
            "port_overrides": { \$exists: true, \$ne: [] },
            "port_overrides.excluded_networkconf_ids": newIdStr,
            "port_overrides.native_networkconf_id": newIdStr
        },
        {
            \$pull: { "port_overrides.\$[].excluded_networkconf_ids": newIdStr }
        }
    );

    print(\`Removed new network ID from excluded_networkconf_ids in port_overrides of device collection: \${result.modifiedCount} documents modified.\`);

    // Verification step
    let verificationCountOld = collection.${documents_variable}({
        "port_overrides": { \$exists: true, \$ne: [] },
        "port_overrides.excluded_networkconf_ids": newIdStr,
        "port_overrides.native_networkconf_id": newIdStr
    });

    print(\`Verification in device collection for port_overrides.excluded_networkconf_ids: Found \${verificationCountOld} documents still containing newIdStr with native match.\`);

    // Log remaining documents
    let documentsAfter = collection.find({
        "port_overrides": { \$exists: true, \$ne: [] },
        "port_overrides.excluded_networkconf_ids": newIdStr,
        "port_overrides.native_networkconf_id": newIdStr
    }).toArray();

    print(\`Documents after removal containing newIdStr with native match: \${documentsAfter.length}\`);
    documentsAfter.forEach(doc => {
        print(\`Document ID: \${doc._id}, Excluded IDs: \${JSON.stringify(doc.port_overrides)}\`);
    });
}

// Call the revised function
removeNewIdFromExcludedIdsIfNative();
EOF
}

cleanup_multiple_default_lan_networks() {
  mongo_command
  get_unifi_api_ports
  get_unifi_application_status
  if [[ "${application_up}" != "true" ]]; then return; fi
  remove_duplicated_networkconf_id() { # Log removed network data and remove the ID from the UniFi Network Application database.
    if [[ "${cleanup_multiple_default_lan_networks_site_desc}" != "${previous_cleanup_multiple_default_lan_networks_site_desc}" ]]; then
      echo -e "${GRAY_R}#${RESET} Cleaning up multiple default networks on site ${cleanup_multiple_default_lan_networks_site_desc}..."
      previous_cleanup_multiple_default_lan_networks_site_desc="${cleanup_multiple_default_lan_networks_site_desc}"
      cleanup_multiple_default_lan_networks_site_desc_message_printed="true"
    fi
    removed_networkconf_data="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('networkconf').find({ _id: ObjectId('${networkconf_id_remove}') })${mongosuffix}")"
    removed_networkconf_info="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('networkconf').deleteMany({ _id: ObjectId('${networkconf_id_remove}') })")"
    echo -e "$(date +%F-%T.%6N) | networkconf data for ${networkconf_id_remove}: ${removed_networkconf_data}" &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
    echo -e "$(date +%F-%T.%6N) | networkconf ${networkconf_id_remove} removal results: ${removed_networkconf_info}" &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
    if [[ "${cleanup_multiple_default_lan_networks_site_desc_message_printed}" == 'true' ]]; then
      echo -e "${GREEN}#${RESET} Successfully cleaned up multiple default LAN networks for site ${cleanup_multiple_default_lan_networks_site_desc}! \\n"
      unset cleanup_multiple_default_lan_networks_site_desc_message_printed
    fi
  }
  check_fields() { # Check if any ID's match criteria
    local id="$1"
    json_output="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('networkconf').find({'_id': ObjectId('""${id}""')})${mongosuffix}")"
    name="$(echo "${json_output}" | jq -r '.[0].name' | tr '[:upper:]' '[:lower:]')"
    ip_subnet="$(echo "${json_output}" | jq -r '.[0].ip_subnet' | tr '[:upper:]' '[:lower:]')"
    dhcpd_stop="$(echo "${json_output}" | jq -r '.[0].dhcpd_stop' | tr '[:upper:]' '[:lower:]')"
    dhcpd_start="$(echo "${json_output}" | jq -r '.[0].dhcpd_start' | tr '[:upper:]' '[:lower:]')"
    domain_name="$(echo "${json_output}" | jq -r '.[0].domain_name' | tr '[:upper:]' '[:lower:]')"
    if [[ "${name}" == "default" && "${ip_subnet}" == "192.168.1.1/24" && "${dhcpd_stop}" == "192.168.1.254" && "${dhcpd_start}" == "192.168.1.6" && "${domain_name}" == "localdomain" ]]; then
      return 0  # Match found
    else
      return 1  # No match
    fi
  }
  cleanup_epoch="$(date +%s)"
  eus_create_directories "data"
  eus_create_directories "data/multiple-default-lan-networks"
  "${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('networkconf').aggregate([{ \"\$match\": { \"attr_no_delete\": true, \"attr_hidden_id\": \"LAN\" } }, { \"\$group\": { \"_id\": \"\$site_id\", \"count\": { \"\$sum\": 1 }, \"ids\": { \"\$push\": \"\$_id\" } } }, { \"\$match\": { \"count\": { \"\$gte\": 2 } } }, { \"\$project\": { \"_id\": 0, \"site_id\": \"\$_id\", \"count\": 1, \"duplicate_ids\": \"\$ids\" } }])${mongosuffix}" 2> /dev/null | jq 'map({count: .count, site_id: .site_id, duplicate_ids: (.duplicate_ids | map(.["$oid"]))})' &> "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json"
  affected_sites_count="$(jq 'length' "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json")"
  if [[ -z "${affected_sites_count}" ]] || [[ "${affected_sites_count}" == 'null' ]]; then
    echo -e "$(date +%F-%T.%6N) | Variable affected_sites_count was \"${affected_sites_count}\", skipping..." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
    return
  fi
  if [[ "${affected_sites_count}" == '0' ]]; then
    rm --force "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json" &> /dev/null
    if [[ "$(jq -r '.scripts."'"${script_name}"'".tasks | to_entries[]? | select(.key | startswith("cleanup-multiple-default-lan-networks")) | .value[]? | ."check-completed" // empty' "${eus_dir}/db/db.json" 2> /dev/null | tail -n1)" != 'true' ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '.scripts."'"${script_name}"'" |= . + {"tasks": (.tasks + {"cleanup-multiple-default-lan-networks ('"${cleanup_epoch}"')":[{"check-completed":"true", "affected-sites":"'"${affected_sites_count}"'"}]})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq '.scripts["'"${script_name}"'"] |= (.tasks += {"cleanup-multiple-default-lan-networks ('"${cleanup_epoch}"')": [{"check-completed":"true", "affected-sites":"'"${affected_sites_count}"'"}]})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
    return
  fi
  duplicate_resolve_cycles="0"
  until [[ "${duplicate_resolve_cycles}" == "${affected_sites_count}" ]]; do
    cleanup_multiple_default_lan_networks_site_id="$(jq -r ".[${duplicate_resolve_cycles}].site_id" "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json" 2> /dev/null)"
    cleanup_multiple_default_lan_networks_site_desc="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('site').find({\"_id\":ObjectId('${cleanup_multiple_default_lan_networks_site_id}')})${mongosuffix}" 2> /dev/null | sed 's/\(ObjectId(\|)\|NumberLong(\)\|ISODate(//g' 2> /dev/null | jq -r '.[].desc' 2> /dev/null)"
    echo -e "${GRAY_R}#${RESET} Checking for multiple default LAN networks for site ${cleanup_multiple_default_lan_networks_site_desc}..."
    declare -A timestamp_map
    while read -r duplicated_id; do
      time_stamp="$("${mongocommand}" --quiet --port 27117 ace --eval 'Math.floor(ObjectId("'"${duplicated_id}"'").getTimestamp().getTime() / 1000)' 2> /dev/null)"
      timestamp_map["$time_stamp"]+="$duplicated_id "
    done < <(jq -r ".[${duplicate_resolve_cycles}].duplicate_ids[]" "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json")
    max_timestamp=""
    for ts in "${!timestamp_map[@]}"; do
      if [[ -z "$max_timestamp" || "$ts" -gt "$max_timestamp" ]]; then
        max_timestamp="$ts"
      fi
    done
    if [[ -n "${timestamp_map[$max_timestamp]}" ]]; then
      echo -e "${GREEN}#${RESET} Successfully found some duplicated default LAN networks for site ${cleanup_multiple_default_lan_networks_site_desc}! \\n"
      networkconf_ids_with_max_time="${timestamp_map[$max_timestamp]}"
      id_count="$(echo "$networkconf_ids_with_max_time" | wc -w)"
      networkconf_id_removed=()
      if [[ "${id_count}" -gt "1" ]]; then
        echo -e "$(date +%F-%T.%6N) | Multiple networkconf IDs found with the same timestamp (${max_timestamp}): ${networkconf_ids_with_max_time}" &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
        matching_ids=()
        any_match="false"
        for networkconf_id in $networkconf_ids_with_max_time; do
          if check_fields "${networkconf_id}"; then
            echo -e "$(date +%F-%T.%6N) | networkconf ID ${networkconf_id} matches the criteria." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
            matching_ids+=("${networkconf_id}")
            any_match="true"
          fi
        done
        if [[ "${any_match}" == "true" ]]; then
          for matching_id in "${matching_ids[@]}"; do
            networkconf_id_remove="${matching_id//[[:space:]]/}"
            echo -e "$(date +%F-%T.%6N) | Processing networkconf ID ${networkconf_id_remove} for removal." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
            remove_duplicated_networkconf_id "${networkconf_id_remove}"
            networkconf_id_removed+=("${networkconf_id_remove}")
          done
        else
          last_id="$(echo "$networkconf_ids_with_max_time" | awk '{print $NF}' | sed 's/[[:space:]]//g')"
          networkconf_id_remove="${last_id}"
          echo -e "$(date +%F-%T.%6N) | No networkconf IDs matched the criteria. Processing networkconf ID ${networkconf_id_remove} for removal." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
          remove_duplicated_networkconf_id "${networkconf_id_remove}"
          networkconf_id_removed+=("${networkconf_id_remove}")
        fi
      else
        networkconf_id_remove="${networkconf_ids_with_max_time//[[:space:]]/}"
        echo -e "$(date +%F-%T.%6N) | Single networkconf ID returned, processing ${networkconf_id_remove} for removal" &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
        remove_duplicated_networkconf_id "${networkconf_id_remove}"
        networkconf_id_removed+=("${networkconf_id_remove}")
      fi
    else
      echo -e "${YELLOW}#${RESET} The script didn't detect and duplicated default LAN networks for site ${cleanup_multiple_default_lan_networks_site_desc}! \\n"
    fi
    ((duplicate_resolve_cycles=duplicate_resolve_cycles+1))
  done
  removed_ids="$(printf "%s\n" "${networkconf_id_removed[@]}")"
  all_ids="$(jq -r '.[].duplicate_ids[]' "${eus_dir}/data/multiple-default-lan-networks/${cleanup_epoch}-data.json")"
  left_over_id="$(grep -Fxv -f <(echo "${removed_ids}") <(echo "${all_ids}"))"
  for removed_id in "${networkconf_id_removed[@]}"; do
    echo -e "${GREEN}#${RESET} Updating references of ID ${removed_id} to ID ${left_over_id} on site ${cleanup_multiple_default_lan_networks_site_desc}..."
    mongo_oldIdStr="${removed_id}"
    mongo_newIdStr="${left_over_id}"
    cleanup_multiple_default_lan_networks_js_script
    echo -e "\\n\\n------- $(date +%F-%T.%6N) -------\\n\\n" &>> "${eus_dir}/logs/${mongo_oldIdStr}.js.log"
    if "${mongocommand}" --quiet --port 27117 ace < "${eus_tmp_directory_location}/${mongo_oldIdStr}.js" &>> "${eus_dir}/logs/${mongo_oldIdStr}.js.log"; then
      echo -e "${GREEN}#${RESET} Successfully updated references of ID ${removed_id} to ID ${left_over_id} on site ${cleanup_multiple_default_lan_networks_site_desc}! \\n"
    else
      echo -e "${RED}#${RESET} Failed to update references of ID ${removed_id} to ID ${left_over_id} on site ${cleanup_multiple_default_lan_networks_site_desc}... \\n"
    fi
  done
  echo -e "${GRAY_R}#${RESET} Restarting the UniFi Network Application..."
  if [[ "${limited_functionality}" == 'true' ]]; then
    if service unifi restart &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"; then echo -e "${GREEN}#${RESET} Successfully restarted the UniFi Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to restart the UniFi Network Application... \\n"; fi
  else
    if systemctl restart unifi &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"; then echo -e "${GREEN}#${RESET} Successfully restarted the UniFi Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to restart the UniFi Network Application... \\n"; fi
  fi
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq '.scripts."'"${script_name}"'" |= . + {"tasks": (.tasks + {"cleanup-multiple-default-lan-networks ('"${cleanup_epoch}"')":[{"check-completed":"true", "affected-sites":"'"${affected_sites_count}"'"}]})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq '.scripts["'"${script_name}"'"] |= (.tasks += {"cleanup-multiple-default-lan-networks ('"${cleanup_epoch}"')": [{"check-completed":"true", "affected-sites":"'"${affected_sites_count}"'"}]})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
}

# Add default repositories
check_default_repositories() {
  get_repo_url
  if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish) ]]; then repo_component="main universe multiverse"; add_repositories; fi
    if [[ "${repo_codename}" =~ (jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main universe multiverse"; add_repositories; fi
    repo_codename_argument="-security"
    repo_component="main universe multiverse"
  elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
    if [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster) ]]; then repo_url_arguments="-security/"; repo_codename_argument="/updates"; repo_component="main"; add_repositories; fi
    if [[ "${repo_codename}" =~ (bullseye|bookworm|trixie|forky|unstable) ]]; then repo_url_arguments="-security/"; repo_codename_argument="-security"; repo_component="main"; add_repositories; fi
    repo_component="main"
  fi
  add_repositories
}

attempt_recover_broken_packages_removal_question() {
  while true; do
    if [[ "${script_option_skip}" != 'true' ]]; then read -rp $'\033[39m#\033[0m Do you allow the script to remove the broken packages? (Y/n) ' yes_no; fi
    case "$yes_no" in
         [Yy]*|"") attempt_recover_broken_packages_remove="true"; break;;
         [Nn]*) attempt_recover_broken_packages_remove="false"; break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
    esac
  done
}

attempt_recover_broken_packages() {
  while IFS= read -r log_file; do
    while IFS= read -r broken_package; do
      broken_package="$(echo "${broken_package}" | xargs)"
      echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/attempt-recover-broken-packages.log"
      if ! dpkg -l | awk '{print $2}' | grep -iq "${broken_package}"; then echo -e "Failed to locate ${broken_package} in dpkg list..." &>> "${eus_dir}/logs/attempt-recover-broken-packages.log"; continue; fi
      echo -e "${GRAY_R}#${RESET} Attempting to recover broken packages..."
      check_dpkg_lock
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install -f &>> "${eus_dir}/logs/attempt-recover-broken-packages.log"; then
        echo -e "${GREEN}#${RESET} Successfully attempted to recover broken packages! \\n"
      else
        echo -e "${RED}#${RESET} Failed to attempt to recover broken packages...\\n"
        failed_attempt_recover_broken_packages="true"
        declare -A vars
        vars["broken_$broken_package"]="true"
        broken_package_key="broken_$broken_package"
      fi
      check_dpkg_lock
      if ! dpkg --get-selections | grep -q "^${broken_package}\s*hold$"; then
        echo -e "${GRAY_R}#${RESET} Attempting to prevent ${broken_package} from screwing over apt..."
        check_dpkg_lock
        if echo "${broken_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/attempt-recover-broken-packages.log"; then
          echo -e "${GREEN}#${RESET} Successfully prevented ${broken_package} from screwing over apt! \\n"
        else
          echo -e "${RED}#${RESET} Failed to prevent ${broken_package} from screwing over apt...\\n"
        fi
      fi
      force_dpkg_configure="true"
      if [[ "${dpkg_interrupted_attempt_recover_broken_check}" != 'true' ]]; then check_dpkg_interrupted; fi
      if [[ "${attempt_recover_broken_packages_remove}" != 'true' ]]; then attempt_recover_broken_packages_removal_question; fi
      if [[ "${failed_attempt_recover_broken_packages}" == 'true' && "${vars[$broken_package_key]}" == 'true' && "${attempt_recover_broken_packages_remove}" == 'true' ]] && apt-mark showmanual | grep -ioq "^$broken_package$"; then
        echo -e "\\n${GRAY_R}#${RESET} Removing the ${broken_package} package so that the files are kept on the system..."
        check_dpkg_lock
        if "$(which dpkg)" --remove --force-remove-reinstreq "${broken_package}" &>> "${eus_dir}/logs/attempt-recover-broken-packages.log"; then
          echo -e "${GREEN}#${RESET} Successfully removed the ${broken_package} package! \\n"
          unset "${vars[$broken_package_key]}"
        else
          echo -e "${RED}#${RESET} Failed to remove the ${broken_package} package...\\n"
        fi
        force_dpkg_configure="true"
        check_dpkg_interrupted
      fi
    done < <(awk 'tolower($0) ~ /errors were encountered while processing/ {flag=1; next} flag { if ($0 ~ /^[ \t]+/) { gsub(/^[ \t]+/, "", $0); print $0 } else { flag=0 } }' "${log_file}" | sort -u | tr -d '\r')
    sed -i "s/Errors were encountered while processing:/Errors were encountered while processing (completed):/g" "${log_file}" 2>> "${eus_dir}/logs/attempt-recover-broken-packages-sed.log"
  done < <(grep -slE '^Errors were encountered while processing:' /tmp/EUS/apt/*.log "${eus_dir}"/logs/*.log | sort -u 2>> /dev/null)
  check_dpkg_interrupted
}

check_unmet_dependencies() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    while IFS= read -r log_file; do
      while read -r dependency; do
        if [[ "${check_unmet_dependencies_repositories_added}" != "true" ]]; then check_default_repositories; check_unmet_dependencies_repositories_added="true"; fi
        dependency_no_version="$(echo "${dependency}" | awk -F' ' '{print $1}')"
        dependency="$(echo "${dependency}" | tr -d '()' | tr -d ',' | sed -e 's/ *= */=/g' -e 's/~//g')"
        if echo "${dependency}" | grep -ioq ">="; then dependency_to_install="${dependency_no_version}"; else dependency_to_install="${dependency}"; fi
        if [[ -n "${dependency_to_install}" ]]; then
          echo -e "Attempting to install unmet dependency: ${dependency_to_install} \\n" &>> "${eus_dir}/logs/unmet-dependency.log"
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${dependency_to_install}" &>> "${eus_dir}/logs/unmet-dependency.log"; then
            sed -i "s/Depends: ${dependency_no_version}/Depends (completed): ${dependency_no_version}/g" "${log_file}" 2>> "${eus_dir}/logs/unmet-dependency-sed.log"
          else
            if [[ -n "$(command -v jq)" ]]; then
              list_of_distro_versions="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/list-versions?distribution=${os_id}" 2> /dev/null | jq -r '.[]' 2> /dev/null)"
            else
              list_of_distro_versions="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/list-versions?distribution=${os_id}" 2> /dev/null | sed -e 's/\[//g' -e 's/\]//g' -e 's/ //g' -e 's/,//g' | grep .)"
            fi
            while read -r version; do
              add_repositories_source_list_override="glennr-install-script-unmet"
              repo_codename="${version}"
              repo_component="main"
              get_repo_url
              add_repositories
              if [[ "${os_id}" == "ubuntu" && "${distro_api}" == "true" ]]; then
                get_repo_url_security_url="true"
                get_repo_url
                repo_codename_argument="-security"
                repo_component="main"
                add_repositories
              elif [[ "${os_id}" == "debian" && "${distro_api}" == "true" ]]; then
                repo_url_arguments="-security/"
                repo_codename_argument="-security"
                repo_component="main"
                add_repositories
              fi
              silent_run_apt_get_update="true"
              run_apt_get_update_with_sha1_fallback
              if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${dependency_to_install}" &>> "${eus_dir}/logs/unmet-dependency.log"; then
                echo -e "\\nSuccessfully installed ${dependency} after adding the repositories for ${version} \\n" &>> "${eus_dir}/logs/unmet-dependency.log"
                sed -i "s/Depends: ${dependency_no_version}/Depends (completed): ${dependency_no_version}/g" "${log_file}" 2>> "${eus_dir}/logs/unmet-dependency-sed.log"
                rm --force "/etc/apt/sources.list.d/glennr-install-script-unmet.${source_file_format}" &> /dev/null
                break
              fi
            done <<< "${list_of_distro_versions}"
            cleanup_codename_mismatch_repos
            if [[ -e "/etc/apt/sources.list.d/glennr-install-script-unmet.${source_file_format}" ]]; then rm --force "/etc/apt/sources.list.d/glennr-install-script-unmet.${source_file_format}" &> /dev/null; fi
          fi
        fi
      done < <(grep "Depends:" "${log_file}" | sed 's/.*Depends: //' | sed -e 's/ but it.*//' -e 's/).*//' | sort | uniq)
      while read -r breaking_package; do
        echo -e "${GRAY_R}#${RESET} Attempting to prevent ${breaking_package} from screwing over apt..."
        if echo "${breaking_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/unmet-dependency-break.log"; then
          echo -e "${GREEN}#${RESET} Successfully prevented ${breaking_package} from screwing over apt! \\n"
          sed -i "s/Breaks: ${breaking_package}/Breaks (completed): ${breaking_package}/g" "${log_file}" 2>> "${eus_dir}/logs/unmet-dependency-break-sed.log"
        else
          echo -e "${RED}#${RESET} Failed to prevent ${breaking_package} from screwing over apt...\\n"
        fi
      done < <(grep -is "Breaks:" "${log_file}" | sed -E 's/^(.*) : Breaks: ([^ ]+).*/\1\n\2/' | sed 's/^[ \t]*//' | sort | uniq)
    done < <(grep -slE '^E: Unable to correct problems, you have held broken packages.|^The following packages have unmet dependencies' /tmp/EUS/apt/*.log "${eus_dir}"/logs/*.log | sort -u 2>> /dev/null)
  fi
}

check_dpkg_interrupted() {
  if "$(which dpkg)" --audit 2> /dev/null | grep -iq "The following packages" 2> /dev/null || [[ "${force_dpkg_configure}" == 'true' ]] || [[ -e "/var/lib/dpkg/info/*.status" ]] || tail -n5 "${eus_dir}/logs/"* | grep -iq "you must manually run 'sudo dpkg --configure -a' to correct the problem\\|you must manually run 'dpkg --configure -a' to correct the problem"; then
    echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/dpkg-interrupted.log"
    echo -e "${GRAY_R}#${RESET} Looks like dpkg was interrupted... running \"dpkg --configure -a\"..." | tee -a "${eus_dir}/logs/dpkg-interrupted.log"
    if DEBIAN_FRONTEND=noninteractive "$(which dpkg)" --configure -a &>> "${eus_dir}/logs/dpkg-interrupted.log"; then
      echo -e "${GREEN}#${RESET} Successfully ran \"dpkg --configure -a\"! \\n"
      unset failed_attempt_recover_broken_packages
    else
      echo -e "${RED}#${RESET} Failed to run \"dpkg --configure -a\"...\\n"
      if [[ "${failed_attempt_recover_broken_packages}" == 'true' ]]; then dpkg_interrupted_attempt_recover_broken_check="true"; attempt_recover_broken_packages; unset failed_attempt_recover_broken_packages; unset dpkg_interrupted_attempt_recover_broken_check; fi
    fi
    while read -r log_file; do
      sed -i 's/--configure -a/--configure -a (completed)/g' "${log_file}" &> /dev/null
    done < <(find "${eus_dir}/logs/" -maxdepth 1 -type f -exec grep -Eil "you must manually run 'sudo dpkg --configure -a' to correct the problem|you must manually run 'dpkg --configure -a' to correct the problem" {} \;)
    unset force_dpkg_configure
  fi
}

check_dpkg_lock() {
  local lock_files=( "/var/lib/dpkg/lock" "/var/lib/apt/lists/lock" "/var/cache/apt/archives/lock" )
  local lock_owner
  for lock_file in "${lock_files[@]}"; do
    if command -v lsof &>/dev/null; then
      lock_owner="$(lsof -F p "${lock_file}" 2>/dev/null | grep -oP '(?<=^p).*')"
    elif command -v fuser &>/dev/null; then
      lock_owner="$(fuser "${lock_file}" 2>/dev/null)"
    fi
    if [[ -n "${lock_owner}" ]]; then
      IFS=$'\n' read -rd '' -a lock_owner_array <<< "$lock_owner"
      if [[ "${#lock_owner_array[@]}" -eq "2" ]]; then
        lock_owner_message="${lock_owner_array[0]} and ${lock_owner_array[1]}"
      else
        lock_owner_message="${lock_owner_array[0]}"
        for ((i = 1; i < "${#lock_owner_array[@]}" - 1; i++)); do lock_owner_message+=", ${lock_owner_array[i]}"; done
        if [[ "${#lock_owner_array[@]}" -gt "1" ]]; then lock_owner_message+=" and ${lock_owner_array[-1]}"; fi
      fi
      echo -e "${GRAY_R}#${RESET} $(echo "${lock_file}" | cut -d'/' -f4) is currently locked by process ${lock_owner_message}... We'll give it 2 minutes to finish."
      echo -e "$(date +%F-%T.%6N) | $(echo "${lock_file}" | cut -d'/' -f4) is currently locked by process ${lock_owner_message}... We'll give it 2 minutes to finish." &>> "${eus_dir}/logs/dpkg-lock.log"
      local timeout="120"
      local start_time
      start_time="$(date +%s)"
      while true; do
        kill -0 "${lock_owner_array[@]}" &>/dev/null
        local kill_result="$?"
        if [[ "$kill_result" -eq "0" ]]; then
          local current_time
          current_time="$(date +%s)"
          local elapsed_time="$((current_time - start_time))"
          if [[ "${elapsed_time}" -ge "${timeout}" ]]; then
            process_killed="true"
            echo -e "$(date +%F-%T.%6N) | Timeout reached. Killing process ${lock_owner_message} forcefully." &>> "${eus_dir}/logs/dpkg-lock.log"
            echo -e "${YELLOW}#${RESET} Timeout reached. Killing process ${lock_owner_message} forcefully. \\n"
            kill -9 "${lock_owner_array[@]}" &>> "${eus_dir}/logs/dpkg-lock.log"
            rm -f "${lock_file}" &>> "${eus_dir}/logs/dpkg-lock.log"
            break
          else
            sleep 1
          fi
        else
          echo -e "${GREEN}#${RESET} $(echo "${lock_file}" | cut -d'/' -f4) is no longer locked! \\n"
          echo -e "$(date +%F-%T.%6N) | $(echo "${lock_file}" | cut -d'/' -f4) is no longer locked!" &>> "${eus_dir}/logs/dpkg-lock.log"
          break
        fi
      done
      if [[ "${process_killed}" == 'true' ]]; then DEBIAN_FRONTEND=noninteractive "$(which dpkg)" --configure -a 2>/dev/null; fi
      check_dpkg_lock
      broken_packages_check
      return
    fi
  done
  check_dpkg_interrupted
}

if ! [[ "${os_codename}" =~ ^(precise|trusty|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|duke|utopic|vivid|wily|yakkety|zesty|artful|unstable|${known_codenames:-unstable})$ ]] || [[ -z "$(command -v apt)" || -z "$(command -v dpkg)" ]]; then
  if [[ -e "/etc/os-release" ]]; then full_os_details="$(sed ':a;N;$!ba;s/\n/\\n/g' /etc/os-release | sed 's/"/\\"/g')"; fi
  if [[ -z "$(command -v apt)" || -z "$(command -v dpkg)" ]]; then non_apt_based_linux="true"; fi
  unsupported_no_modify="true"
  get_distro
  if [[ "${non_apt_based_linux}" != 'true' ]]; then distro_support_missing_report="$(curl "${curl_argument[@]}" -X POST -H "Content-Type: application/json" -d "{\"distribution\": \"${os_id}\", \"codename\": \"${os_codename}\", \"script-name\": \"${script_name}\", \"script-version\": \"${local_version}\", \"full-os-details\": \"${full_os_details}\"}" https://api.glennr.nl/api/missing-distro-support 2> /dev/null | jq -r '.[]' 2> /dev/null)"; fi
  if [[ "${script_option_debug}" != 'true' ]]; then clear; fi
  header_red
  if [[ "${non_apt_based_linux}" == 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} It looks like you're using a Linux distribution (${os_id} ${os_codename}) that doesn't use the APT package manager.\\n${GRAY_R}#${RESET} The script is only made for distributions that use the APT package manager..."
  elif [[ "${distro_support_missing_report}" == "OK" ]]; then
    echo -e "${GRAY_R}#${RESET} The script does not (yet) support ${os_id} ${os_codename}, and Glenn R. has been informed about it..."
  else
    echo -e "${GRAY_R}#${RESET} The script does not yet support ${os_id} ${os_codename}..."
  fi
  echo -e "${GRAY_R}#${RESET} Feel free to contact Glenn R. (AmazedMender16) on the UI Community if you need help with installing your UniFi Network Application.\\n\\n"
  author
  eus_exit 1
fi

check_package_cache_file_corruption() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    if grep -ioqE '^E: The package cache file is corrupted\\|^E: Problem with MergeList\\|^E: Unable to parse package file\\|Splitting up .* into data and signature failed' /tmp/EUS/apt/*.log; then
      rm -r /var/lib/apt/lists/* &> "${eus_dir}/logs/package-cache-corruption.log"
      mkdir /var/lib/apt/lists/partial &> "${eus_dir}/logs/package-cache-corruption.log"
      repository_changes_applied="true"
    fi
  fi
}

check_extended_states_corruption() {
  while IFS= read -r log_file; do
    if [[ -e "/var/lib/apt/extended_states" ]]; then
      mv "/var/lib/apt/extended_states" "/var/lib/apt/extended_states.EUS-corruption-detect-$(date +%s).bak" &>> "${eus_dir}/logs/apt-extended-states-corruption.log"
      repository_changes_applied="true"
    fi
    sed -i "s|Unable to parse package file /var/lib/apt/extended_states|Unable to parse package file (completed) /var/lib/apt/extended_states|g" "${log_file}" 2>> "${eus_dir}/logs/apt-extended-states-corruption.log"
  done < <(grep -slE '^E: Unable to parse package file /var/lib/apt/extended_states' /tmp/EUS/apt/*.log "${eus_dir}"/logs/*.log | sort -u 2>> /dev/null)
}

https_died_unexpectedly_check() {
  while IFS= read -r log_file; do
    if [[ -n "${GNUTLS_CPUID_OVERRIDE}" ]] && grep -sq "GNUTLS_CPUID_OVERRIDE=" "/etc/environment" &> /dev/null; then
      previous_value="$(grep "GNUTLS_CPUID_OVERRIDE=" "/etc/environment" | cut -d '=' -f2)"
      if [[ "${https_died_unexpectedly_check_logged_1}" != 'true' ]] && [[ "${previous_value}" == "0x1" ]]; then echo -e "$(date +%F-%T.%6N) | Previous GNUTLS_CPUID_OVERRIDE value is: ${previous_value}" &>> "${eus_dir}/logs/https-died-unexpectedly.log"; https_died_unexpectedly_check_logged_1="true"; fi
      if [[ "${previous_value}" != "0x1" ]]; then
        if sed -i 's/^GNUTLS_CPUID_OVERRIDE=.*/GNUTLS_CPUID_OVERRIDE=0x1/' "/etc/environment" &>> "${eus_dir}/logs/https-died-unexpectedly.log"; then
          echo -e "$(date +%F-%T.%6N) | Successfully updated GNUTLS_CPUID_OVERRIDE to 0x1!" &>> "${eus_dir}/logs/https-died-unexpectedly.log"
          # shellcheck disable=SC1091
          source /etc/environment
          repository_changes_applied="true"
        else
          echo -e "$(date +%F-%T.%6N) | Failed to update GNUTLS_CPUID_OVERRIDE to 0x1..." &>> "${eus_dir}/logs/https-died-unexpectedly.log"
        fi
      fi
    else
      echo -e "$(date +%F-%T.%6N) | Adding \"export GNUTLS_CPUID_OVERRIDE=0x1\" to /etc/environment..." &>> "${eus_dir}/logs/https-died-unexpectedly.log"
      if echo "export GNUTLS_CPUID_OVERRIDE=0x1" &>> /etc/environment; then
        echo -e "$(date +%F-%T.%6N) | Successfully added \"export GNUTLS_CPUID_OVERRIDE=0x1\" to /etc/environment..." &>> "${eus_dir}/logs/https-died-unexpectedly.log"
        # shellcheck disable=SC1091
        source /etc/environment
        repository_changes_applied="true"
      else
        echo -e "$(date +%F-%T.%6N) | Failed to add \"export GNUTLS_CPUID_OVERRIDE=0x1\" to /etc/environment..." &>> "${eus_dir}/logs/https-died-unexpectedly.log"
      fi
    fi
    sed -i "s/Method https has died unexpectedly\!/Method https has died unexpectedly (completed)\!/g" "${log_file}" 2>> "${eus_dir}/logs/https-died-unexpectedly.log"
  done < <(grep -slE '^E: Method https has died unexpectedly!' /tmp/EUS/apt/*.log "${eus_dir}"/logs/*.log | sort -u 2>> /dev/null)
}

check_time_date_for_repositories() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    if grep -ioqE '^E: Release file for .* is not valid yet \(invalid for another' /tmp/EUS/apt/*.log; then
      get_timezone
      if [[ -n "$(command -v jq)" ]]; then current_api_time="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | jq -r '."current_time_ns"' 2> /dev/null | sed '/null/d')"; else current_api_time="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | grep -o '"current_time_ns":"[^"]*"' | cut -d'"' -f4)"; fi
      if [[ "${current_api_time}" != "$(date +"%Y-%m-%d %H:%M")" ]]; then
        if command -v timedatectl &> /dev/null; then
          ntp_status="$(timedatectl show --property=NTP 2> /dev/null | awk -F '[=]' '{print $2}')"
          if [[ -z "${ntp_status}" ]]; then ntp_status="$(timedatectl status 2> /dev/null | grep -i ntp | cut -d':' -f2 | sed -e 's/ //g')"; fi
          if [[ -z "${ntp_status}" ]]; then ntp_status="$(timedatectl status 2> /dev/null | grep "systemd-timesyncd" | awk -F '[:]' '{print$2}' | sed -e 's/ //g')"; fi
          if [[ "${ntp_status}" == 'yes' ]]; then if "$(which dpkg)" -l systemd-timesyncd 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then timedatectl set-ntp false &>> "${eus_dir}/logs/invalid-time.log"; fi; fi
          if [[ -n "$(command -v jq)" ]]; then
            timedatectl set-time "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | jq -r '."current_time"' 2> /dev/null | sed '/null/d')" &>> "${eus_dir}/logs/invalid-time.log"
          else
            timedatectl set-time "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | grep -o '"current_time":"[^"]*"' | cut -d'"' -f4)" &>> "${eus_dir}/logs/invalid-time.log"
          fi
          if "$(which dpkg)" -l systemd-timesyncd 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then timedatectl set-ntp true &>> "${eus_dir}/logs/invalid-time.log"; fi
          repository_changes_applied="true"
        elif command -v date &> /dev/null; then
          if [[ -n "$(command -v jq)" ]]; then
            date +%Y%m%d -s "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | jq -r '."current_time"' 2> /dev/null | sed '/null/d' | cut -d' ' -f1)" &>> "${eus_dir}/logs/invalid-time.log"
            date +%T -s "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | jq -r '."current_time"' 2> /dev/null | sed '/null/d' | cut -d' ' -f2)" &>> "${eus_dir}/logs/invalid-time.log"
          else
            date +%Y%m%d -s "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | grep -o '"current_time":"[^"]*"' | cut -d'"' -f4 | cut -d' ' -f1)" &>> "${eus_dir}/logs/invalid-time.log"
            date +%T -s "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/current-time?timezone=${timezone}" 2> /dev/null | grep -o '"current_time":"[^"]*"' | cut -d'"' -f4 | cut -d' ' -f2)" &>> "${eus_dir}/logs/invalid-time.log"
          fi
          repository_changes_applied="true"
        fi
      fi
    fi
  fi
}

cleanup_malformed_repositories() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    while IFS= read -r line; do
      if [[ "${cleanup_malformed_repositories_found_message}" != 'true' ]]; then
        echo -e "${GRAY_R}#${RESET} There appear to be malformed repositories..."
        cleanup_malformed_repositories_found_message="true"
      fi
      cleanup_malformed_repositories_file_path="$(echo "${line}" | sed -n 's/.*\(in sources file \|in source file \|in source list \|in list file \)\([^ ]*\).*/\2/p')"
      cleanup_malformed_repositories_line_number="$(echo "${line}" | cut -d':' -f2 | cut -d' ' -f1)"
      if [[ -f "${cleanup_malformed_repositories_file_path}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Backing up file before modification: ${cleanup_malformed_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
        {
          echo "----- BEGIN ORIGINAL FILE: ${cleanup_malformed_repositories_file_path} -----"
          cat "${cleanup_malformed_repositories_file_path}"
          echo "----- END ORIGINAL FILE: ${cleanup_malformed_repositories_file_path} -----"
        } &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
        if [[ "${cleanup_malformed_repositories_file_path}" == *".sources" ]]; then
          # Handle deb822 format
          entry_block_start_line="$(awk -v cleanup_line="${cleanup_malformed_repositories_line_number}" 'BEGIN { block = 0; in_block = 0; start_line = 0 } /^[^#]/ { if (!in_block) { start_line = NR; in_block = 1; } } /^$/ { if (in_block) { block++; in_block = 0; if (block == cleanup_line) { print start_line; } } } END { if (in_block) { block++; if (block == cleanup_line) { print start_line; } } }' "${cleanup_malformed_repositories_file_path}")"
          entry_block_end_line="$(awk -v start_line="$entry_block_start_line" ' NR > start_line && NF == 0 { print NR-1; found=1; exit } NR > start_line { last_non_blank=NR } END { if (!found) print last_non_blank }' "${cleanup_malformed_repositories_file_path}")"
          if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
          sed -i "${entry_block_start_line},${entry_block_end_line}s/^/#/" "${cleanup_malformed_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
        elif [[ "${cleanup_malformed_repositories_file_path}" == *".list" ]]; then
          # Handle regular format
          sed -i "${cleanup_malformed_repositories_line_number}s/^/#/" "${cleanup_malformed_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
        else
          mv "${cleanup_malformed_repositories_file_path}" "${eus_dir}/repository/$(basename "${cleanup_malformed_repositories_file_path}").corrupted" &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
        fi
        cleanup_malformed_repositories_changes_made="true"
        echo -e "$(date +%F-%T.%6N) | Malformed repository commented out in '${cleanup_malformed_repositories_file_path}' at line $cleanup_malformed_repositories_line_number" &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
      else
        echo -e "$(date +%F-%T.%6N) | Warning: Invalid file path '${cleanup_malformed_repositories_file_path}'. Skipping." &>> "${eus_dir}/logs/cleanup-malformed-repository-lists.log"
      fi
    done < <(grep -E '^E: Malformed entry |^E: Malformed line |^E: Malformed stanza |^E: Type .* is not known on line' /tmp/EUS/apt/*.log | awk -F': Malformed entry |: Malformed line |: Malformed stanza |: Type .*is not known on line ' '{print $2}' | sort -u 2>> /dev/null)
    if [[ "${cleanup_malformed_repositories_changes_made}" = 'true' ]]; then
      echo -e "${GREEN}#${RESET} The malformed repositories have been commented out! \\n"
      repository_changes_applied="true"
    fi   
    unset cleanup_malformed_repositories_found_message
    unset cleanup_malformed_repositories_changes_made
  fi
}

cleanup_duplicated_repositories() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    while IFS= read -r line; do
      if [[ "${cleanup_duplicated_repositories_found_message}" != 'true' ]]; then
        echo -e "${GRAY_R}#${RESET} There appear to be duplicated repositories..."
        cleanup_duplicated_repositories_found_message="true"
      fi
      cleanup_duplicated_repositories_file_path="$(echo "${line}" | cut -d':' -f1)"
      cleanup_duplicated_repositories_line_number="$(echo "${line}" | cut -d':' -f2 | cut -d' ' -f1)"
      if [[ -f "${cleanup_duplicated_repositories_file_path}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Backing up file before modification: ${cleanup_duplicated_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
        {
          echo "----- BEGIN ORIGINAL FILE: ${cleanup_duplicated_repositories_file_path} -----"
          cat "${cleanup_duplicated_repositories_file_path}"
          echo "----- END ORIGINAL FILE: ${cleanup_duplicated_repositories_file_path} -----"
        } &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
        if [[ "${cleanup_duplicated_repositories_file_path}" == *".sources" ]]; then
          # Handle deb822 format
          entry_block_start_line="$(awk 'BEGIN { block = 0 } { if ($0 ~ /^Types:/) { block++ } if (block == '"$cleanup_duplicated_repositories_line_number"') { print NR; exit } }' "${cleanup_duplicated_repositories_file_path}")"
          entry_block_end_line="$(awk -v start_line="$entry_block_start_line" ' NR > start_line && NF == 0 { print NR-1; found=1; exit } NR > start_line { last_non_blank=NR } END { if (!found) print last_non_blank }' "${cleanup_duplicated_repositories_file_path}")"
          if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
          sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${cleanup_duplicated_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
        elif [[ "${cleanup_duplicated_repositories_file_path}" == *".list" ]]; then
          # Handle regular format
          sed -i "${cleanup_duplicated_repositories_line_number}s/^/#/" "${cleanup_duplicated_repositories_file_path}" &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
        fi
        cleanup_duplicated_repositories_changes_made="true"
        echo -e "$(date +%F-%T.%6N) | Duplicates commented out in '${cleanup_duplicated_repositories_file_path}' at line $cleanup_duplicated_repositories_line_number" &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
      else
        echo -e "$(date +%F-%T.%6N) | Warning: Invalid file path '${cleanup_duplicated_repositories_file_path}'. Skipping." &>> "${eus_dir}/logs/cleanup-duplicate-repository-lists.log"
      fi
    done < <(grep -E '^W: Target .+ is configured multiple times in ' "/tmp/EUS/apt/"*.log | awk -F' is configured multiple times in ' '{print $2}' | sort -u 2>> /dev/null)
    if [[ "${cleanup_duplicated_repositories_changes_made}" = 'true' ]]; then
      echo -e "${GREEN}#${RESET} The duplicated repositories have been commented out! \\n"
      repository_changes_applied="true"
    fi
    unset cleanup_duplicated_repositories_found_message
    unset cleanup_duplicated_repositories_changes_made
  fi
}

cleanup_unavailable_repositories() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    if ! [[ -e "${eus_dir}/logs/upgrade.log" ]]; then return; fi
    while read -r domain; do
      if grep -isq "certificate verification" "/tmp/EUS/apt/"*.log && [[ "${force_http_repositories}" != 'true' ]]; then force_http_repositories="true"; fi
      if ! grep -sq "^#.*${domain}" /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources 2> /dev/null; then
        if [[ "${cleanup_unavailable_repositories_found_message}" != 'true' ]]; then
          echo -e "${GRAY_R}#${RESET} There are repositories that are causing issues..."
          cleanup_unavailable_repositories_found_message="true"
        fi
        for file in /etc/apt/sources.list.d/*.sources; do
          if grep -sq "${domain}" "${file}"; then
            entry_block_start_line="$(awk '!/^#/ && /Types:/ { types_line=NR } /'"${domain}"'/ && !/^#/ && !seen[types_line]++ { print types_line }' "${file}" | head -n1)"
            entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "${file}")"
            if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
            sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${file}" &>> "${eus_dir}/logs/cleanup-unavailable-repository-lists.log"
            cleanup_unavailable_repositories_changes_made="true"
            echo -e "$(date +%F-%T.%6N) | Unavailable repository with domain ${domain} has been commented out in '${file}'" &>> "${eus_dir}/logs/cleanup-unavailable-repository-lists.log"
          fi
        done
        if sed -i -e "/^[^#].*${domain}/ s|^deb|# deb|g" /etc/apt/sources.list /etc/apt/sources.list.d/*.list &>> "${eus_dir}/logs/cleanup-unavailable-repository-lists.log"; then
          cleanup_unavailable_repositories_changes_made="true"
          echo -e "$(date +%F-%T.%6N) | Unavailable repository with domain ${domain} has been commented out" &>> "${eus_dir}/logs/cleanup-unavailable-repository-lists.log"
        fi
      fi
    done < <(awk '/Unauthorized|Failed/ {for (i=1; i<=NF; i++) if ($i ~ /^https?:\/\/([^\/]+)/) {split($i, parts, "/"); print parts[3]}}' "/tmp/EUS/apt/"*.log | sort -u 2>> /dev/null)
    if [[ "${cleanup_unavailable_repositories_changes_made}" = 'true' ]]; then
      echo -e "${GREEN}#${RESET} Repositories causing errors have been commented out! \\n"
      repository_changes_applied="true"
    fi
    unset cleanup_unavailable_repositories_found_message
    unset cleanup_unavailable_repositories_changes_made
  fi
}

cleanup_conflicting_repositories() {
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then
    while IFS= read -r logfile; do
      while IFS= read -r line; do
        if [[ ${line} == *"Conflicting values set for option Trusted regarding source"* ]]; then
          if [[ "${cleanup_conflicting_repositories_found_message_1}" != 'true' ]]; then
            echo -e "${GRAY_R}#${RESET} There appear to be repositories with conflicting details..."
            cleanup_conflicting_repositories_found_message_1="true"
          fi
          # Extract the conflicting source URL and remove trailing slash
          source_url="$(echo "${line}" | grep -oP 'source \Khttps?://[^ /]*' | sed -e 's/ //g' -e 's/http[s]:\/\///g')"
          # Extract package name and version from the conflicting source URL
          package_name="$(echo "${line}" | awk -F'/' '{print $(NF-1)}' | sed 's/ //g')"
          version="$(echo "${line}" | awk -F'/' '{print $NF}' | sed 's/ //g')"
          # Loop through each file and awk to comment out the conflicting source
          while read -r file_with_conflict; do
            if [[ "${cleanup_conflicting_repositories_message_1}" != 'true' ]]; then
              echo -e "$(date +%F-%T.%6N) | Conflicting Trusted values for ${source_url}" &>> "${eus_dir}/logs/trusted-repository-conflict.log"
              cleanup_conflicting_repositories_message_1="true"
            fi
            if [[ "${file_with_conflict}" == *".sources" ]]; then
              # Handle deb822 format
              entry_block_start_line="$(awk -v source_url="${source_url}" '!/^#/ && /Types:/ { types_line=NR } index($0, source_url) && !/^#/ && !seen[types_line]++ { print types_line }' "${file_with_conflict}" | head -n1)"
              entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "${file_with_conflict}")"
              if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
              sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${file_with_conflict}" &>> "${eus_dir}/logs/trusted-repository-conflict.log"
            elif [[ "${file_with_conflict}" == *".list" ]]; then
              # Handle regular format
              if awk -v source="${source_url}" -v package="${package_name}" -v ver="${version}" '
                $0 ~ source && $0 ~ package && $0 ~ ver {
                  if ($0 !~ /^#/) {
                    print "#" $0;
                  } else {
                    print $0;
                  }
                  next
                } 
                1' "${file_with_conflict}" &> tmpfile; then mv tmpfile "${file_with_conflict}" &> /dev/null; cleanup_conflicting_repositories_changes_made="true"; fi
            fi
            echo -e "$(date +%F-%T.%6N) | awk command executed for ${file_with_conflict}" &>> "${eus_dir}/logs/trusted-repository-conflict.log"
          done < <(grep -sl "^deb.*${source_url}.*${package_name}.*${version}\\|^URIs: .*${source_url}" /etc/apt/sources.list /etc/apt/sources.list.d/* /etc/apt/sources.list.d/*.sources | awk '!NF || !seen[$0]++')
          break
        elif [[ ${line} == *"Conflicting values set for option Signed-By regarding source"* ]]; then
          if [[ "${cleanup_conflicting_repositories_found_message_2}" != 'true' ]]; then
            echo -e "${GRAY_R}#${RESET} There appear to be repositories with conflicting details..."
            cleanup_conflicting_repositories_found_message_2="true"
          fi
          # Extract the conflicting source URL and keys
          conflicting_source="$(echo "${line}" | grep -oP 'https?://[^ ]+' | sed -e 's/\/$//' -e 's/http[s]:\/\///g')"  # Remove trailing slash and http[s]://
          key1="$(echo "${line}" | grep -oP '/\S+\.gpg' | head -n 1 | sed 's/ //g')"
          key2="$(echo "${line}" | grep -oP '!= \S+\.gpg' | sed 's/!= //g' | sed 's/ //g')"
          # Loop through each file and awk to comment out the conflicting source
          while read -r file_with_conflict; do
            if [[ "${cleanup_conflicting_repositories_message_2}" != 'true' ]]; then
              echo -e "$(date +%F-%T.%6N) | Conflicting Signed-By values for ${conflicting_source}" &>> "${eus_dir}/logs/signed-by-repository-conflict.log"
              echo -e "$(date +%F-%T.%6N) | Conflicting keys: ${key1} != ${key2}" &>> "${eus_dir}/logs/signed-by-repository-conflict.log"
              cleanup_conflicting_repositories_message_2="true"
            fi
            if [[ "${file_with_conflict}" == *".sources" ]]; then
              # Handle deb822 format
              entry_block_start_line="$(awk -v conflicting_source="${conflicting_source}" '!/^#/ && /Types:/ { types_line=NR } index($0, conflicting_source) && !/^#/ && !seen[types_line]++ { print types_line }' "${file_with_conflict}" | head -n1)"
              entry_block_end_line="$(awk -v start_line="$entry_block_start_line" 'NR > start_line && NF == 0 { print NR-1; exit } END { if (NR > start_line && NF > 0) print NR }' "${file_with_conflict}")"
              if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
              sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${file_with_conflict}" &>> "${eus_dir}/logs/trusted-repository-conflict.log"
            elif [[ "${file_with_conflict}" == *".list" ]]; then
              # Handle regular format
              if awk -v source="${conflicting_source}" -v key1="${key1}" -v key2="${key2}" '
                !/^#/ && $0 ~ source && (($0 ~ key1) || (key2 != "" && $0 ~ key2)) {
                  print "#" $0;
                  next
                } 
                1' "${file_with_conflict}" &> tmpfile; then mv tmpfile "${file_with_conflict}" &> /dev/null; cleanup_conflicting_repositories_changes_made="true"; fi
            fi
            echo -e "$(date +%F-%T.%6N) | awk command executed for ${file_with_conflict}" &>> "${eus_dir}/logs/signed-by-repository-conflict.log"
          done < <(
            # Prefer the script's own repository files so user/distribution entries are not disabled.
            conflict_files="$(grep -sl "^deb.*${conflicting_source}\\|^URIs: .*${conflicting_source}" /etc/apt/sources.list.d/glennr-install-script* 2> /dev/null)"
            if [[ -z "${conflict_files}" ]]; then conflict_files="$(grep -sl "^deb.*${conflicting_source}\\|^URIs: .*${conflicting_source}" /etc/apt/sources.list /etc/apt/sources.list.d/* /etc/apt/sources.list.d/*.sources)"; fi
            echo "${conflict_files}" | awk '!NF || !seen[$0]++')
          break
        fi
      done < "${logfile}"
    done < <(grep -il "Conflicting values set for option Trusted regarding source\|Conflicting values set for option Signed-By regarding source" "/tmp/EUS/apt/"*.log 2>> /dev/null)
    if [[ "${cleanup_conflicting_repositories_changes_made}" = 'true' ]]; then
      echo -e "${GREEN}#${RESET} Repositories causing errors have been commented out! \\n"
      repository_changes_applied="true"
    fi
    unset cleanup_conflicting_repositories_found_message_1
    unset cleanup_conflicting_repositories_found_message_2
    unset cleanup_conflicting_repositories_changes_made
  fi
}

eus_apt_sha1_needed() {
  grep -qsiE 'SHA1 is not considered secure|Policy rejected|second pre-image resistance|sqv returned an error code' /tmp/EUS/apt/apt-update.log
}

eus_apt_sha1_enable() {
  [[ -n "$EUS_APT_SHA1_POLICY_FILE" ]] && return 0
  echo -e "$(date +%F-%T.%6N) | Enabling SHA-1 workaround for apt." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
  if [[ "${silent_run_apt_get_update}" != "true" ]]; then
    echo -e "${GRAY_R}#${RESET} Enabling SHA-1 workaround for apt..."
  fi
  EUS_APT_SHA1_POLICY_FILE="$(mktemp)" || {
    echo -e "$(date +%F-%T.%6N) | Failed to enable the SHA-1 workaround (mktemp)." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
    return 1
  }
  printf '%s\n' '[hash_algorithms]' 'sha1 = "always"' > "$EUS_APT_SHA1_POLICY_FILE" || {
    echo -e "$(date +%F-%T.%6N) | Failed to enable the SHA-1 workaround (write policy)." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
    return 1
  }
  chmod 0644 "$EUS_APT_SHA1_POLICY_FILE" 2>/dev/null || true
  if [[ -r "$EUS_APT_SHA1_POLICY_FILE" ]]; then
    EUS_APT_ENV=( env APT_SEQUOIA_CRYPTO_POLICY="$EUS_APT_SHA1_POLICY_FILE" )
    echo -e "$(date +%F-%T.%6N) | Successfully enabled the SHA-1 workaround." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
    if [[ "${silent_run_apt_get_update}" != "true" ]]; then
      echo -e "${GREEN}#${RESET} Successfully enabled the SHA-1 workaround! \\n"
    fi
    return 0
  fi
  echo -e "$(date +%F-%T.%6N) | Failed to enable the SHA-1 workaround (policy not readable)." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
  if [[ "${silent_run_apt_get_update}" != "true" ]]; then
    echo -e "${RED}#${RESET} Failed to enable the SHA-1 workaround... \\n"
  fi
  return 1
}

eus_apt_sha1_disable() {
  [[ -z "$EUS_APT_SHA1_POLICY_FILE" ]] && return 0
  echo -e "$(date +%F-%T.%6N) | Disabling the SHA-1 workaround for apt." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
  if [[ "${silent_run_apt_get_update}" != "true" ]]; then
    echo -e "${GRAY_R}#${RESET} Disabling the SHA-1 workaround for apt..."
  fi
  if rm -f "$EUS_APT_SHA1_POLICY_FILE"; then
    EUS_APT_SHA1_POLICY_FILE=""
    EUS_APT_ENV=()
    echo -e "$(date +%F-%T.%6N) | Successfully disabled the SHA-1 workaround." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
    if [[ "${silent_run_apt_get_update}" != "true" ]]; then
      echo -e "${GREEN}#${RESET} Successfully disabled the SHA-1 workaround! \\n"
    fi
    return 0
  fi
  echo -e "$(date +%F-%T.%6N) | Failed to disable the SHA-1 workaround." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
  if [[ "${silent_run_apt_get_update}" != "true" ]]; then
    echo -e "${RED}#${RESET} Failed to disable the SHA-1 workaround... \\n"
  fi
  return 1
}

run_apt_get_update_with_sha1_fallback() {
  eus_apt_sha1_disable
  run_apt_get_update
  if eus_apt_sha1_needed; then
    echo -e "$(date +%F-%T.%6N) | SHA-1 signature rejection detected; retrying apt-get update with workaround." &>> "${eus_dir}/logs/apt-sha1-workaround.log"
    if eus_apt_sha1_enable; then
      run_apt_get_update
      eus_apt_sha1_disable
    fi
  fi
}

check_apt_proxy_blocks() {
  local proxy_code proxy_reason proxy_action proxy_addr proxy_hosts hosts_pattern configured_proxy
  [[ -s "/tmp/EUS/apt/apt-update.log" ]] || return 0
  configured_proxy="$(apt-config dump 2> /dev/null | grep -iE '^Acquire::(http|https)::Proxy(::[^ ]+)? ' | awk -F'"' '{print $2}' | grep -viE '^(DIRECT|)$' | head -n1 | sed -E 's#(://)[^/@]*@#\1***@#')"
  hosts_pattern='^(W|E): Failed to fetch .*'
  if grep -qiE 'Invalid response from proxy: HTTP/[0-9.]+ [45][0-9]{2}' "/tmp/EUS/apt/apt-update.log"; then
    proxy_code="$(grep -oiE 'Invalid response from proxy: HTTP/[0-9.]+ [45][0-9]{2}' "/tmp/EUS/apt/apt-update.log" | head -n1 | awk '{print $NF}')"
    case "${proxy_code}" in
      407) proxy_reason="requires authentication (HTTP 407)"; proxy_action="Please add valid credentials to your apt proxy configuration and run the script again." ;;
      403) proxy_reason="denied access (HTTP 403)"; proxy_action="Please ask your network administrator to allow the repositories listed above through the proxy." ;;
      *)   proxy_reason="returned an error (HTTP ${proxy_code})"; proxy_action="Please check the proxy configuration/logs, or ask your network administrator." ;;
    esac
    hosts_pattern='^(W|E): Failed to fetch .*Invalid response from proxy'
  elif [[ -n "${configured_proxy}" ]] && grep -qiE 'Certificate verification failed|certificate is NOT trusted|certificate issuer is unknown' "/tmp/EUS/apt/apt-update.log"; then
    proxy_reason="appears to intercept HTTPS and its CA certificate is not trusted by this system"; proxy_action="Please install your proxy's CA certificate on this system, or ask your network administrator."
  elif [[ -n "${configured_proxy}" ]] && grep -qiE 'Could not connect to|Connection failed|Connection timed out|Could not resolve' "/tmp/EUS/apt/apt-update.log"; then
    proxy_reason="could not be reached"; proxy_action="Please verify that the proxy is online and reachable from this system."
  else
    return 0
  fi
  proxy_hosts="$(grep -E "${hosts_pattern}" "/tmp/EUS/apt/apt-update.log" | grep -oE 'https?://[^/ ]+' | awk -F/ '{print $3}' | sort -u | paste -sd ',' - | sed 's/,/, /g')"
  proxy_addr="$(grep -E 'Invalid response from proxy|Could not connect|Connection (failed|timed out)' "/tmp/EUS/apt/apt-update.log" | grep -oE '\[IP: [^]]+\]' | head -n1 | sed -E 's/^\[IP: (.*) ([0-9]+)\]$/\1:\2/')"
  if [[ -z "${proxy_addr}" ]]; then proxy_addr="${configured_proxy}"; fi
  echo -e "$(date +%F-%T.%6N) | Proxy ${proxy_addr:-unknown} ${proxy_reason} | hosts: ${proxy_hosts:-unknown}" &>> "${eus_dir}/logs/http-proxy.log"
  if [[ "${apt_proxy_notified}" != 'true' ]]; then
    apt_proxy_notified="true"
    echo -e "${RED}#${RESET} Your proxy${proxy_addr:+ (${proxy_addr})} ${proxy_reason}!"
    if [[ -n "${proxy_hosts}" ]]; then echo -e "${YELLOW}#${RESET} Affected repositories: ${proxy_hosts}"; fi
    echo -e "${YELLOW}#${RESET} Packages from these repositories can't be downloaded, which may cause missing dependencies. ${proxy_action}\\n"
    sleep 30
  fi
}

run_apt_get_update() {
  eus_directory_location="/tmp/EUS"
  eus_create_directories "apt"
  if [[ "${run_with_apt_fix_missing}" == 'true' ]] || [[ -z "${afm_first_run}" ]]; then apt_fix_missing_option="--fix-missing"; afm_first_run="1"; unset run_with_apt_fix_missing; IFS=' ' read -r -a apt_fix_missing <<< "${apt_fix_missing_option}"; fi
  if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Running apt-get update..."; fi
  echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/apt-update.log"
  if "${EUS_APT_ENV[@]}" apt-get update "${apt_fix_missing[@]}" 2>&1 | tee -a "${eus_dir}/logs/apt-update.log" > /tmp/EUS/apt/apt-update.log; then
    if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then
      if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GREEN}#${RESET} Successfully ran apt-get update! \\n"; fi
    else
      if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${YELLOW}#${RESET} Something went wrong during running apt-get update! \\n"; fi
    fi
  fi
  if grep -ioq "fix-missing" /tmp/EUS/apt/apt-update.log; then run_with_apt_fix_missing="true"; return; else unset apt_fix_missing; fi
  grep -o 'NO_PUBKEY.*' /tmp/EUS/apt/apt-update.log | sed 's/NO_PUBKEY //g' | tr ' ' '\n' | awk '!a[$0]++' &> /tmp/EUS/apt/missing_keys
  if [[ -s "/tmp/EUS/apt/missing_keys_done" || -s "/tmp/EUS/apt/missing_keys_failed" ]]; then
    while read -r key_done; do
      if grep -ioq "${key_done}" /tmp/EUS/apt/missing_keys; then sed -i "/${key_done}/d" /tmp/EUS/apt/missing_keys; fi
    done < <(cat /tmp/EUS/apt/missing_keys_done /tmp/EUS/apt/missing_keys_failed 2> /dev/null)
  fi
  if [[ -s /tmp/EUS/apt/missing_keys ]]; then
    if "$(which dpkg)" -l dirmngr 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      while read -r key; do
        if [[ -z "${key}" ]]; then continue; fi
        if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Key ${key} is missing.. adding!"; fi
        locate_http_proxy
        if [[ -n "$http_proxy" ]]; then
          if apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --keyserver-options http-proxy="${http_proxy}" --recv-keys "$key" &>> "${eus_dir}/logs/key-recovery.log"; then
            echo "${key}" &>> /tmp/EUS/apt/missing_keys_done
            unset fail_key
            if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GREEN}#${RESET} Successfully added key ${key}!\\n"; fi
          else
            fail_key="true"
          fi
        elif [[ -f /etc/apt/apt.conf ]]; then
          apt_http_proxy="$(grep "http.*Proxy" /etc/apt/apt.conf | awk '{print $2}' | sed 's/[";]//g')"
          if [[ -n "${apt_http_proxy}" ]]; then
            if apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --keyserver-options http-proxy="${apt_http_proxy}" --recv-keys "$key" &>> "${eus_dir}/logs/key-recovery.log"; then
              echo "${key}" &>> /tmp/EUS/apt/missing_keys_done
              unset fail_key
              if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GREEN}#${RESET} Successfully added key ${key}!\\n"; fi
            else
              fail_key="true"
            fi
          fi
        else
          if apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv "$key" &>> "${eus_dir}/logs/key-recovery.log"; then echo "${key}" &>> /tmp/EUS/apt/missing_keys_done; if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GREEN}#${RESET} Successfully added key ${key}!\\n"; fi; else fail_key="true"; fi
        fi
        if [[ "${fail_key}" == 'true' ]]; then
          if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${RED}#${RESET} Failed to add key ${key}... \\n"; fi
          if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Trying different method to get key: ${key}"; fi
          gpg -vvv --debug-all --keyserver keyserver.ubuntu.com --recv-keys "${key}" &> /tmp/EUS/apt/failed_key
          debug_key="$(grep "KS_GET" /tmp/EUS/apt/failed_key | grep -io "0x.*")"
          if curl "${curl_argument[@]}" "https://keyserver.ubuntu.com/pks/lookup?op=get&search=${debug_key}" | gpg -o "/tmp/EUS/apt/EUS-${key}.gpg" --dearmor --yes &> /dev/null; then
            if mv "/tmp/EUS/apt/EUS-${key}.gpg" /etc/apt/trusted.gpg.d/; then
              if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GREEN}#${RESET} Successfully added key ${key}!\\n"; fi
              repository_key_location="/etc/apt/trusted.gpg.d/EUS-${key}.gpg"
              check_repository_key_permissions
              echo "${key}" &>> /tmp/EUS/apt/missing_keys_done
            else
              if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${RED}#${RESET} Failed to add key ${key}... \\n"; fi
              echo "${key}" &>> /tmp/EUS/apt/missing_keys_failed
            fi
          else
            if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${RED}#${RESET} Failed to add key ${key}... \\n"; fi
            echo "${key}" &>> /tmp/EUS/apt/missing_keys_failed
          fi
          unset fail_key
        fi
        sleep 1
      done < /tmp/EUS/apt/missing_keys
    else
      if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Keys appear to be missing..."; fi; sleep 1
      if [[ "${silent_run_apt_get_update}" != "true" ]]; then echo -e "${YELLOW}#${RESET} Required package dirmngr is missing... cannot recover keys... \\n"; fi
    fi
    "${EUS_APT_ENV[@]}" apt-get update &> /tmp/EUS/apt/apt-update.log
    if "$(which dpkg)" -l dirmngr 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then if grep -qo 'NO_PUBKEY.*' /tmp/EUS/apt/apt-update.log; then run_apt_get_update; fi; fi
  fi
  check_apt_proxy_blocks
  check_package_cache_file_corruption
  check_extended_states_corruption
  https_died_unexpectedly_check
  check_time_date_for_repositories
  cleanup_malformed_repositories
  cleanup_duplicated_repositories
  cleanup_unavailable_repositories
  cleanup_conflicting_repositories
  if [[ "${repository_changes_applied}" == 'true' ]]; then unset repository_changes_applied; run_apt_get_update_with_sha1_fallback; fi
  unset silent_run_apt_get_update
}

check_add_mongodb_repo_variable() {
  if [[ -e "/tmp/EUS/mongodb/check_add_mongodb_repo_variable" ]]; then rm --force "/tmp/EUS/mongodb/check_add_mongodb_repo_variable" &> /dev/null; fi
  check_add_mongodb_repo_variables=( "add_mongodb_30_repo" "add_mongodb_32_repo" "add_mongodb_34_repo" "add_mongodb_36_repo" "add_mongodb_40_repo" "add_mongodb_42_repo" "add_mongodb_44_repo" "add_mongodb_50_repo" "add_mongod_50_repo" "add_mongodb_60_repo" "add_mongod_60_repo" "add_mongodb_70_repo" "add_mongod_70_repo" "add_mongodb_80_repo" "add_mongod_80_repo" )
  for mongodb_repo_variable in "${check_add_mongodb_repo_variables[@]}"; do if [[ "${!mongodb_repo_variable}" == 'true' ]]; then if echo "${mongodb_repo_variable}" &>> /tmp/EUS/mongodb/check_add_mongodb_repo_variable; then unset "${mongodb_repo_variable}"; fi; fi; done
}

reverse_check_add_mongodb_repo_variable() {
  local add_mongodb_repo_variable
  if [[ -e "/tmp/EUS/mongodb/check_add_mongodb_repo_variable" ]]; then
    while read -r add_mongodb_repo_variable; do
      declare -n add_mongodb_xx_repo="$add_mongodb_repo_variable"
      # shellcheck disable=SC2034
      add_mongodb_xx_repo="true"
    done < "/tmp/EUS/mongodb/check_add_mongodb_repo_variable"
  fi
}

get_mongodb_org_v() {
  mongodb_org_v="$("$(which dpkg)" -l | grep -E "(mongodb-server|mongodb-org-server|mongodb-10gen|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | sed '/tool/d' | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
}

add_glennr_repo() {
  local repo_family="${1}"   # mongod or temurin
  local repo_version="${2}"  # 5.0 / 8.0 / 25 / etc
  check_dns apt.glennr.nl
  if [[ "${force_http_repositories}" != 'true' ]]; then repo_http_https="https"; else repo_http_https="http"; fi
  local repo_component=""
  local repo_display_version=""
  case "${repo_family}" in
    mongod)
      repo_display_version="${repo_version}"
      repo_component="mongod/${repo_version}"
      ;;
    temurin)
      repo_display_version="${repo_version}"
      repo_component="temurin/${repo_version}"
      ;;
    *)
      abort_reason="Unsupported Glenn R. APT repository type: ${repo_family}"
      abort
      ;;
  esac
  if [[ "${os_codename}" =~ (stretch) ]]; then
    glennr_repo_codename="repo stretch"
    glennr_apt_key_name="glennr-apt-public-rsa"
  elif [[ "${os_codename}" =~ (buster|bullseye|bookworm|trixie|forky) ]]; then
    glennr_repo_codename="repo ${os_codename}"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (unstable) ]]; then
    glennr_repo_codename="repo forky"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki) ]]; then
    glennr_repo_codename="repo xenial"
    glennr_apt_key_name="glennr-apt-public-rsa"
  elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
    glennr_repo_codename="repo bionic"
    glennr_apt_key_name="glennr-apt-public-rsa"
  elif [[ "${os_codename}" =~ (focal|groovy|hirsute|impish) ]]; then
    glennr_repo_codename="repo focal"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (jammy|kinetic|lunar|mantic) ]]; then
    glennr_repo_codename="repo jammy"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (noble|oracular) ]]; then
    glennr_repo_codename="repo noble"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (plucky|questing) ]]; then
    glennr_repo_codename="repo plucky"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  elif [[ "${os_codename}" =~ (resolute|stonking) ]]; then
    glennr_repo_codename="repo resolute"
    glennr_apt_key_name="glennr-apt-public-ed25519"
  else
    glennr_repo_codename="repo xenial"
    glennr_apt_key_name="glennr-apt-public-rsa"
  fi
  if [[ "${try_http_glennr_mongod_repo}" == 'true' ]]; then
    repo_http_https="http"
    try_http_glennr_repo_text_1=" using the HTTP protocol"
    try_http_glennr_repo_text_2=" with the HTTP protocol"
  fi
  if ! gpg --list-packets "/etc/apt/keyrings/${glennr_apt_key_name}.gpg" &> /dev/null; then
    echo -e "${GRAY_R}#${RESET} Adding key for the Glenn R. APT Repository..."
    aptkey_depreciated
    echo -e "$(date +%F-%T.%6N) | apt.glennr.nl repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
    if [[ "${apt_key_deprecated}" == 'true' ]]; then
      curl "${curl_argument[@]}" -fSL "${repo_http_https}://get.glennr.nl/apt/keys/${glennr_apt_key_name}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | gpg -o "/etc/apt/keyrings/${glennr_apt_key_name}.gpg" --dearmor --yes &> /dev/null
      glennr_pipe_status=( "${PIPESTATUS[@]}" )
      glennr_curl_exit_status="${glennr_pipe_status[0]}"
      glennr_gpg_exit_status="${glennr_pipe_status[2]}"
      if [[ "${glennr_curl_exit_status}" -eq "0" && "${glennr_gpg_exit_status}" -eq "0" && -s "/etc/apt/keyrings/${glennr_apt_key_name}.gpg" ]]; then
        echo -e "${GREEN}#${RESET} Successfully added the key for the Glenn R. APT Repository! \n"
        signed_by_value=" signed-by=/etc/apt/keyrings/${glennr_apt_key_name}.gpg"
        deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/${glennr_apt_key_name}.gpg"
        repository_key_location="/etc/apt/keyrings/${glennr_apt_key_name}.gpg"
        check_repository_key_permissions
      else
        abort_reason="Failed to add the key for the Glenn R. APT Repository."
        abort
      fi
    else
      curl "${curl_argument[@]}" -fSL "${repo_http_https}://get.glennr.nl/apt/keys/${glennr_apt_key_name}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | apt-key add - &> /dev/null
      glennr_pipe_status=( "${PIPESTATUS[@]}" )
      glennr_curl_exit_status="${glennr_pipe_status[0]}"
      glennr_apt_key_exit_status="${glennr_pipe_status[2]}"
      if [[ "${glennr_curl_exit_status}" -eq "0" && "${glennr_apt_key_exit_status}" -eq "0" ]]; then
        echo -e "${GREEN}#${RESET} Successfully added the key for the Glenn R. APT Repository! \n"
      else
        abort_reason="Failed to add the key for the Glenn R. APT Repository."
        abort
      fi
    fi
  else
    if [[ "${apt_key_deprecated}" == 'true' ]]; then
      signed_by_value=" signed-by=/etc/apt/keyrings/${glennr_apt_key_name}.gpg"
      deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/${glennr_apt_key_name}.gpg"
    fi
  fi
  echo -e "${GRAY_R}#${RESET} Adding the Glenn R. APT repository for ${repo_family} ${repo_display_version}${try_http_glennr_repo_text_1}..."
  if [[ "${architecture}" == 'arm64' ]]; then
    arch="arch=arm64"
  elif [[ "${architecture}" == 'amd64' ]]; then
    arch="arch=amd64"
  else
    arch="arch=amd64,arm64"
  fi
  if [[ "${use_deb822_format}" == 'true' ]]; then
    repo_entry="Types: deb\nURIs: ${repo_http_https}://apt.glennr.nl/$(echo "${glennr_repo_codename}" | awk -F' ' '{print $1}')\nSuites: $(echo "${glennr_repo_codename}" | awk -F' ' '{print $2}')\nComponents: ${repo_component}\nArchitectures: ${arch//arch=/}${deb822_signed_by_value}"
  else
    repo_entry="deb [ ${arch}${signed_by_value} ] ${repo_http_https}://apt.glennr.nl/${glennr_repo_codename} ${repo_component}"
  fi
  repo_file="/etc/apt/sources.list.d/glennr-${repo_family}-${repo_display_version}.${source_file_format}"
  if echo -e "${repo_entry}" > "${repo_file}"; then
    echo -e "${GREEN}#${RESET} Successfully added the Glenn R. APT repository for ${repo_family} ${repo_display_version}${try_http_glennr_repo_text_2}!\n"
    glennr_mongod_repository_check
    run_apt_get_update_with_sha1_fallback
  else
    abort_reason="Failed to add the Glenn R. APT repository for ${repo_family} ${repo_display_version}${try_http_glennr_repo_text_2}."
    abort
  fi
  unset signed_by_value
  unset deb822_signed_by_value
  unset try_http_glennr_repo_text_1
  unset try_http_glennr_repo_text_2
}

# https://github.com/AmazedMender16/mongodb-no-avx-patch
add_glennr_mongod_repo() {
  glennr_mongod_v="$("$(which dpkg)" -l | grep "${gr_mongod_name}" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  if [[ "${glennr_mongod_v::2}" == '50' ]] || [[ "${add_mongod_50_repo}" == 'true' ]]; then
    mongod_version_major_minor="5.0"
  fi
  if [[ "${glennr_mongod_v::2}" == '60' ]] || [[ "${add_mongod_60_repo}" == 'true' ]]; then
    mongod_version_major_minor="6.0"
  fi
  if [[ "${glennr_mongod_v::2}" == '70' ]] || [[ "${add_mongod_70_repo}" == 'true' ]]; then
    mongod_version_major_minor="7.0"
  fi
  if [[ "${glennr_mongod_v::2}" == '80' ]] || [[ "${add_mongod_80_repo}" == 'true' ]]; then
    mongod_version_major_minor="8.0"
  fi
  if [[ -n "${mongod_version_major_minor}" ]]; then
    add_glennr_repo "mongod" "${mongod_version_major_minor}"
    if [[ "${mongodb_key_update}" != 'true' ]]; then
      mongod_upgrade_to_version_with_dot="$(apt-cache policy "${gr_mongod_name}" | grep -i "${mongo_version_max_with_dot}" | grep -i Candidate | sed -e 's/ //g' -e 's/*//g' | cut -d':' -f2)"
      if [[ -z "${mongod_upgrade_to_version_with_dot}" ]]; then
        mongod_upgrade_to_version_with_dot="$(apt-cache policy "${gr_mongod_name}" | grep -i "${mongo_version_max_with_dot}" | sed -e 's/500//g' -e 's/-1//g' -e 's/100//g' -e 's/ //g' -e '/http/d' -e 's/*//g' | cut -d':' -f2 | sed '/mongod/d' | sed 's/*//g' | sort -r -V | head -n 1)"
      fi
      if [[ -z "${mongod_upgrade_to_version_with_dot}" && "${try_http_glennr_mongod_repo}" != "true" ]]; then
        try_http_glennr_mongod_repo="true"
        add_glennr_mongod_repo
        return
      fi
      mongod_upgrade_to_version="${mongod_upgrade_to_version_with_dot//./}"
      if [[ "${mongod_upgrade_to_version::2}" == "${mongo_version_max}" ]]; then
        install_mongod_version="${mongod_upgrade_to_version_with_dot}"
        install_mongod_version_with_equality_sign="=${mongod_upgrade_to_version_with_dot}"
      fi
    fi
  fi
  unset glennr_mongod_v
}

add_extra_repo_mongodb() {
  unset repo_component
  unset repo_url
  if [[ "${os_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
    if [[ "${architecture}" =~ (amd64|i386) ]]; then
      if [[ "${add_extra_repo_mongodb_security}" == 'true' ]]; then
        get_repo_url_security_url="true"
        get_repo_url
        repo_codename_argument="-security"
        repo_component="main"
      fi
    else
      repo_url="${http_or_https}://ports.ubuntu.com"
    fi
  fi
  if [[ -z "${repo_component}" ]]; then repo_component="main"; fi
  if [[ -z "${repo_url}" ]]; then get_repo_url; fi
  repo_codename="${add_extra_repo_mongodb_codename}"
  get_repo_url
  add_repositories
  unset add_extra_repo_mongodb_security
  unset add_extra_repo_mongodb_codename
}

add_mongodb_repo() {
  if [[ "${glennr_compiled_mongod}" == 'true' ]] || "$(which dpkg)" -l "${gr_mongod_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then add_glennr_mongod_repo; fi
  check_dns repo.mongodb.org
  # if any "add_mongodb_xx_repo" is true, (set skip_mongodb_org_v to true, this is disabled).
  mongodb_add_repo_variables=( "add_mongodb_30_repo" "add_mongodb_32_repo" "add_mongodb_34_repo" "add_mongodb_36_repo" "add_mongodb_40_repo" "add_mongodb_42_repo" "add_mongodb_44_repo" "add_mongodb_50_repo" "add_mongod_50_repo" "add_mongodb_60_repo" "add_mongod_60_repo" "add_mongodb_70_repo" "add_mongod_70_repo" "add_mongodb_80_repo" "add_mongod_80_repo" )
  for add_repo_variable in "${mongodb_add_repo_variables[@]}"; do if [[ "${!add_repo_variable}" == 'true' ]]; then mongodb_add_repo_variables_true_statements+=("${add_repo_variable}"); fi; done
  if [[ "${mongodb_key_update}" == 'true' ]]; then skip_mongodb_org_v="true"; fi
  if [[ "${skip_mongodb_org_v}" != 'true' ]]; then
    if "$(which dpkg)" -l "${gr_mongod_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      mongodb_org_v="$("$(which dpkg)" -l | grep "${gr_mongod_name}" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
    else
      mongodb_org_v="$("$(which dpkg)" -l | grep "mongodb-org-server" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
    fi
  fi
  if [[ "${force_http_repositories}" != 'true' ]]; then repo_http_https="https"; else repo_http_https="http"; fi
  if [[ "${mongodb_org_v::2}" == '30' ]] || [[ "${add_mongodb_30_repo}" == 'true' ]]; then
    if [[ "${architecture}" == "arm64" ]]; then add_mongodb_34_repo="true"; unset add_mongodb_30_repo; fi
    mongodb_version_major_minor="3.0"
    if [[ "${os_codename}" =~ (precise) ]]; then
      mongodb_codename="ubuntu precise"
      mongodb_repo_type="multiverse"
    elif [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
      mongodb_codename="ubuntu trusty"
      mongodb_repo_type="multiverse"
    elif [[ "${os_codename}" == "wheezy" ]]; then
      mongodb_codename="debian wheezy"
      mongodb_repo_type="main"
    else
      mongodb_codename="ubuntu trusty"
      mongodb_repo_type="multiverse"
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '32' ]] || [[ "${add_mongodb_32_repo}" == 'true' ]]; then
    if [[ "${architecture}" == "arm64" ]]; then add_mongodb_34_repo="true"; unset add_mongodb_32_repo; fi
    mongodb_version_major_minor="3.2"
    if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
      mongodb_codename="ubuntu trusty"
      mongodb_repo_type="multiverse"
    elif [[ "${os_codename}" == "jessie" ]]; then
      mongodb_codename="debian jessie"
      mongodb_repo_type="main"
    else
      mongodb_codename="ubuntu xenial"
      mongodb_repo_type="multiverse"
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '34' ]] || [[ "${add_mongodb_34_repo}" == 'true' ]]; then
    mongodb_version_major_minor="3.4"
    if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
      mongodb_codename="ubuntu trusty"
      mongodb_repo_type="multiverse"
    elif [[ "${os_codename}" == "jessie" ]]; then
      mongodb_codename="debian jessie"
      mongodb_repo_type="main"
    else
      mongodb_codename="ubuntu xenial"
      mongodb_repo_type="multiverse"
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '36' ]] || [[ "${add_mongodb_36_repo}" == 'true' ]]; then
    mongodb_version_major_minor="3.6"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
        mongodb_codename="ubuntu trusty"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|bionic|tara|tessa|tina|tricia|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|bionic|tara|tessa|tina|tricia|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" == "jessie" ]]; then
        mongodb_codename="debian jessie"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian stretch"
        mongodb_repo_type="main"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '40' ]] || [[ "${add_mongodb_40_repo}" == 'true' ]]; then
    mongodb_version_major_minor="4.0"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
        mongodb_codename="ubuntu trusty"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|utopic|vivid|wily|yakkety|zesty|artful) ]]; then
        mongodb_codename="ubuntu trusty"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" == "jessie" ]]; then
        mongodb_codename="debian jessie"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian stretch"
        mongodb_repo_type="main"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '42' ]] || [[ "${add_mongodb_42_repo}" == 'true' ]]; then
    mongodb_version_major_minor="4.2"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (stretch) ]]; then
        mongodb_codename="debian stretch"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian buster"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|hera|juno|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '44' ]] || [[ "${add_mongodb_44_repo}" == 'true' ]]; then
    mongodb_version_major_minor="4.4"
    if [[ "${avx_compatible}" != "true" ]]; then mongo_version_locked="4.4.18"; fi
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (buster|bullseye|bookworm|trixie|forky|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (stretch) ]]; then
        mongodb_codename="debian stretch"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian buster"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '50' ]] || [[ "${add_mongodb_50_repo}" == 'true' ]]; then
    mongodb_version_major_minor="5.0"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (stretch) ]]; then
        mongodb_codename="debian stretch"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (buster) ]]; then
        mongodb_codename="debian buster"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian bullseye"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '60' ]] || [[ "${add_mongodb_60_repo}" == 'true' ]]; then
    mongodb_version_major_minor="6.0"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    else
      if [[ "${os_codename}" =~ (stretch|buster) ]]; then
        mongodb_codename="debian buster"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian bullseye"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki) ]]; then
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
        mongodb_codename="ubuntu bionic"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (focal|groovy|hirsute|impish) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu xenial"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '70' ]] || [[ "${add_mongodb_70_repo}" == 'true' ]]; then
    mongodb_version_major_minor="7.0"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|buster|bullseye|focal|groovy|hirsute|impish) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (stretch|buster) ]]; then
          add_extra_repo_mongodb_codename="bullseye"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (bookworm|trixie|forky|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
          add_extra_repo_mongodb_security="true"
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
        fi
      fi
    else
      if [[ "${os_codename}" =~ (stretch|buster) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (stretch|buster) ]]; then
          add_extra_repo_mongodb_codename="bullseye"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (bullseye) ]]; then
        mongodb_codename="debian bullseye"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian bookworm"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno|focal|groovy|hirsute|impish) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
          add_extra_repo_mongodb_security="true"
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "${mongodb_org_v::2}" == '80' ]] || [[ "${add_mongodb_80_repo}" == 'true' ]]; then
    mongodb_version_major_minor="8.0"
    if [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${architecture}" != "amd64" ]]; then
      if [[ "${os_codename}" =~ (stretch|buster|bullseye|focal|groovy|hirsute|impish) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (stretch|buster) ]]; then
          add_extra_repo_mongodb_codename="bullseye"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (jammy|kinetic|lunar|mantic|bookworm) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (trixie|forky|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu noble"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
          add_extra_repo_mongodb_security="true"
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
        fi
      fi
    else
      if [[ "${os_codename}" =~ (stretch|buster) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (stretch|buster) ]]; then
          add_extra_repo_mongodb_codename="bullseye"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (bullseye|bookworm|trixie|forky|unstable) ]]; then
        mongodb_codename="debian bookworm"
        mongodb_repo_type="main"
      elif [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno|focal|groovy|hirsute|impish) ]]; then
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
        if [[ "${os_codename}" =~ (xenial|sarah|serena|sonya|sylvia|loki|bionic|tara|tessa|tina|tricia|hera|juno) ]]; then
          add_extra_repo_mongodb_security="true"
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
          add_extra_repo_mongodb_codename="focal"
          add_extra_repo_mongodb
        fi
      elif [[ "${os_codename}" =~ (jammy|kinetic|lunar|mantic) ]]; then
        mongodb_codename="ubuntu jammy"
        mongodb_repo_type="multiverse"
      elif [[ "${os_codename}" =~ (noble|oracular|plucky|questing|resolute|stonking) ]]; then
        mongodb_codename="ubuntu noble"
        mongodb_repo_type="multiverse"
      else
        mongodb_codename="ubuntu focal"
        mongodb_repo_type="multiverse"
      fi
    fi
  fi
  if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/mongodb-release?version=${mongodb_version_major_minor}" 2> /dev/null | jq -r '.expired' 2> /dev/null)" == 'true' ]]; then trusted_mongodb_repo=" trusted=yes"; deb822_trusted_mongodb_repo="\nTrusted: yes"; fi
  mongodb_key_check_time="$(date +%s)"
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq --arg mongodb_key_check_time "${mongodb_key_check_time}" '."database" += {"mongodb-key-last-check": "'"${mongodb_key_check_time}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq --arg mongodb_key_check_time "$mongodb_key_check_time" '.database += {"mongodb-key-last-check": $mongodb_key_check_time}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
  if [[ "${try_different_mongodb_repo}" == 'true' ]]; then try_different_mongodb_repo_test="a different"; try_different_mongodb_repo_test_2="different "; else try_different_mongodb_repo_test="the"; try_different_mongodb_repo_test_2=""; fi
  if [[ "${try_http_mongodb_repo}" == 'true' ]]; then repo_http_https="http"; try_different_mongodb_repo_test="a HTTP instead of HTTPS"; try_different_mongodb_repo_test_2="HTTP "; else try_different_mongodb_repo_test="the"; try_different_mongodb_repo_test_2=""; fi
  if [[ -n "${mongodb_version_major_minor}" ]]; then
    if gpg --list-packets "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" &> /dev/null && [[ "${mongodb_key_update}" != 'true' ]]; then if [[ "$(gpg --show-keys --with-colons "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" 2> /dev/null | awk -F':' '$1=="pub"{print $7}' | head -n1)" -le "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/mongodb-release?version=${mongodb_version_major_minor}" 2> /dev/null | jq -r '.updated' 2> /dev/null)" ]]; then expired_existing_mongodb_key="true"; fi; fi
    if [[ "${mongodb_version_major_minor}" != "4.4" ]]; then unset mongo_version_locked; fi
    if ! gpg --list-packets "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" &> /dev/null || [[ "${expired_existing_mongodb_key}" == 'true' ]] || [[ "${mongodb_key_update}" == 'true' ]] || [[ "${try_different_mongodb_repo}" == 'true' ]] || [[ "${try_http_mongodb_repo}" == 'true' ]]; then
      echo -e "${GRAY_R}#${RESET} Adding key for MongoDB ${mongodb_version_major_minor}..."
      aptkey_depreciated
      if [[ "${apt_key_deprecated}" == 'true' ]]; then
        echo -e "$(date +%F-%T.%6N) | pgp.mongodb.com repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
        curl "${curl_argument[@]}" -fSL "${repo_http_https}://pgp.mongodb.com/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | gpg -o "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" --dearmor --yes &> /dev/null
        mongodb_pipe_status=( "${PIPESTATUS[@]}" )
        mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
        mongodb_gpg_exit_status="${mongodb_pipe_status[2]}"
        if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_gpg_exit_status}" -eq "0" && -s "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" ]]; then
          echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
          signed_by_value=" signed-by=/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"
          repository_key_location="/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; check_repository_key_permissions
        else
          echo -e "$(date +%F-%T.%6N) | www.mongodb.org repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
          curl "${curl_argument[@]}" -fSL "${repo_http_https}://www.mongodb.org/static/pgp/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | gpg -o "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" --dearmor --yes &> /dev/null
          mongodb_pipe_status=( "${PIPESTATUS[@]}" )
          mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
          mongodb_gpg_exit_status="${mongodb_pipe_status[2]}"
          if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_gpg_exit_status}" -eq "0" && -s "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" ]]; then
            echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
            signed_by_value=" signed-by=/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"
            repository_key_location="/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; check_repository_key_permissions
          else
             echo -e "$(date +%F-%T.%6N) | pgp.mongodb.com repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
            curl "${curl_argument[@]}" --insecure -fSL "${repo_http_https}://pgp.mongodb.com/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | gpg -o "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" --dearmor --yes &> /dev/null
            mongodb_pipe_status=( "${PIPESTATUS[@]}" )
            mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
            mongodb_gpg_exit_status="${mongodb_pipe_status[2]}"
            if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_gpg_exit_status}" -eq "0" && -s "/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg" ]]; then
              echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
              signed_by_value=" signed-by=/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"
              repository_key_location="/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; check_repository_key_permissions
            else
              abort_reason="Failed to add the key for MongoDB ${mongodb_version_major_minor}."
              abort
            fi
          fi
        fi
      else
        echo -e "$(date +%F-%T.%6N) | pgp.mongodb.com repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
        curl "${curl_argument[@]}" -fSL "${repo_http_https}://pgp.mongodb.com/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | apt-key add - &> /dev/null
        mongodb_pipe_status=( "${PIPESTATUS[@]}" )
        mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
        mongodb_apt_key_exit_status="${mongodb_pipe_status[2]}"
        if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_apt_key_exit_status}" -eq "0" ]]; then
          echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
        else
          echo -e "$(date +%F-%T.%6N) | www.mongodb.org repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
          curl "${curl_argument[@]}" -fSL "${repo_http_https}://www.mongodb.org/static/pgp/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | apt-key add - &> /dev/null
          mongodb_pipe_status=( "${PIPESTATUS[@]}" )
          mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
          mongodb_apt_key_exit_status="${mongodb_pipe_status[2]}"
          if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_apt_key_exit_status}" -eq "0" ]]; then
            echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
          else
            echo -e "$(date +%F-%T.%6N) | pgp.mongodb.com repository key.\n" &>> "${eus_dir}/logs/repository-keys.log"
            curl "${curl_argument[@]}" --insecure -fSL "${repo_http_https}://pgp.mongodb.com/server-${mongodb_version_major_minor}.asc" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | apt-key add - &> /dev/null
            mongodb_pipe_status=( "${PIPESTATUS[@]}" )
            mongodb_curl_exit_status="${mongodb_pipe_status[0]}"
            mongodb_apt_key_exit_status="${mongodb_pipe_status[2]}"
            if [[ "${mongodb_curl_exit_status}" -eq "0" && "${mongodb_apt_key_exit_status}" -eq "0" ]]; then
              echo -e "${GREEN}#${RESET} Successfully added the key for MongoDB ${mongodb_version_major_minor}! \n"
            else
              abort_reason="Failed to add the key for MongoDB ${mongodb_version_major_minor}."
              abort
            fi
          fi
        fi
      fi
    else
      if [[ "${apt_key_deprecated}" == 'true' ]]; then signed_by_value=" signed-by=/etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/mongodb-server-${mongodb_version_major_minor}.gpg"; fi
    fi
    echo -e "${GRAY_R}#${RESET} Adding ${try_different_mongodb_repo_test} MongoDB ${mongodb_version_major_minor} repository..."
    if [[ "${architecture}" == 'arm64' ]]; then arch="arch=arm64"; elif [[ "${architecture}" == 'amd64' ]]; then arch="arch=amd64"; else arch="arch=amd64,arm64"; fi
    if [[ "${use_deb822_format}" == 'true' ]]; then
      # DEB822 format
      mongodb_repo_entry="Types: deb\nURIs: ${repo_http_https}://repo.mongodb.org/apt/$(echo "${mongodb_codename}" | awk -F" " '{print $1}')\nSuites: $(echo "${mongodb_codename}" | awk -F" " '{print $2}')/mongodb-org/${mongodb_version_major_minor}\nComponents: ${mongodb_repo_type}${deb822_signed_by_value}\nArchitectures: ${arch//arch=/}${deb822_trusted_mongodb_repo}"
    else
      # Traditional format
      mongodb_repo_entry="deb [ ${arch}${signed_by_value}${trusted_mongodb_repo} ] ${repo_http_https}://repo.mongodb.org/apt/${mongodb_codename}/mongodb-org/${mongodb_version_major_minor} ${mongodb_repo_type}"
    fi
    if echo -e "${mongodb_repo_entry}" > "/etc/apt/sources.list.d/mongodb-org-${mongodb_version_major_minor}.${source_file_format}"; then
      echo -e "${GREEN}#${RESET} Successfully added the ${try_different_mongodb_repo_test_2}MongoDB ${mongodb_version_major_minor} repository!\\n" && sleep 2
      if [[ "${mongodb_key_update}" != 'true' ]]; then
        run_apt_get_update_with_sha1_fallback
        mongodb_org_upgrade_to_version_with_dot="$(apt-cache policy mongodb-org-server | grep -i "${mongo_version_max_with_dot}" | grep -i Candidate | sed -e 's/ //g' -e 's/*//g' | cut -d':' -f2)"
        if [[ -z "${mongodb_org_upgrade_to_version_with_dot}" ]]; then mongodb_org_upgrade_to_version_with_dot="$(apt-cache policy mongodb-org-server | grep -i "${mongo_version_max_with_dot}" | sed -e 's/500//g' -e 's/-1//g' -e 's/100//g' -e 's/ //g' -e '/http/d' -e 's/*//g' | cut -d':' -f2 | sed '/mongodb/d' | sort -r -V | head -n 1)"; fi
        if [[ "${mongodb_downgrade_process}" == "true" && -n "${previous_mongodb_version_with_dot}" ]]; then
          unset mongodb_org_upgrade_to_version_with_dot
          mongodb_org_upgrade_to_version_with_dot="$(apt-cache policy mongodb-org-server | grep -i "${previous_mongodb_version_with_dot}" | grep -i Candidate | sed -e 's/ //g' -e 's/*//g' | cut -d':' -f2)"
          if [[ -z "${mongodb_org_upgrade_to_version_with_dot}" ]]; then mongodb_org_upgrade_to_version_with_dot="$(apt-cache policy mongodb-org-server | grep -i "${previous_mongodb_version_with_dot}" | sed -e 's/500//g' -e 's/-1//g' -e 's/100//g' -e 's/ //g' -e '/http/d' -e 's/*//g' | cut -d':' -f2 | sed '/mongodb/d' | sort -r -V | head -n 1)"; fi
        fi
        if [[ -z "${mongodb_org_upgrade_to_version_with_dot}" && "${try_http_mongodb_repo}" != "true" ]]; then try_http_mongodb_repo="true"; add_mongodb_repo; return; fi
        mongodb_org_upgrade_to_version="${mongodb_org_upgrade_to_version_with_dot//./}"
        if [[ -n "${mongo_version_locked}" ]]; then install_mongodb_version="${mongo_version_locked}"; install_mongodb_version_with_equality_sign="=${mongo_version_locked}"; fi
        if [[ "${mongodb_org_upgrade_to_version::2}" == "${mongo_version_max}" ]] || [[ "${mongodb_downgrade_process}" == "true" ]]; then
          if [[ -z "${mongo_version_locked}" ]]; then
            install_mongodb_version="${mongodb_org_upgrade_to_version_with_dot}"
            install_mongodb_version_with_equality_sign="=${mongodb_org_upgrade_to_version_with_dot}"
          fi
        fi
      fi
    else
      abort_reason="Failed to add the ${try_different_mongodb_repo_test_2}MongoDB ${mongodb_version_major_minor} repository."
      abort
    fi
  fi
  unset skip_mongodb_org_v
  unset signed_by_value
  unset deb822_signed_by_value
  unset deb822_trusted_mongodb_repo
  unset trusted_mongodb_repo
}

# Decide on Network Application file to download.
if [[ "${unifi_core_system}" == 'true' ]]; then
  if [[ "${unifi_native_system}" == 'true' ]]; then
    unifi_deb_file_name="unifi-native_sysvinit"
  else
    unifi_deb_file_name="unifi-uos_sysvinit"
  fi
else
  unifi_deb_file_name="unifi_sysvinit_all"
fi

# Install needed packages if not installed
install_required_packages() {
  sleep 2
  installing_required_package="yes"
  header
  echo -e "${GRAY_R}#${RESET} Installing required packages for the script..\\n"
  run_apt_get_update_with_sha1_fallback
  sleep 2
}
apt_get_install_package() {
  if [[ "${old_openjdk_version}" == 'true' ]]; then
    apt_get_install_package_variable="update"; apt_get_install_package_variable_2="updated"
  else
    apt_get_install_package_variable="install"; apt_get_install_package_variable_2="installed"
  fi
  run_apt_get_update_with_sha1_fallback
  check_dpkg_lock
  echo -e "\\n------- ${required_package} installation ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/apt.log"
  echo -e "${GRAY_R}#${RESET} Trying to ${apt_get_install_package_variable} ${required_package%%:*}..."
  if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${required_package}" 2>&1 | tee -a "${eus_dir}/logs/apt.log" > /tmp/EUS/apt/apt.log; then
    if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then
      echo -e "${GREEN}#${RESET} Successfully ${apt_get_install_package_variable_2} ${required_package%%:*}! \\n"; sleep 2
    else
      echo -e "${RED}#${RESET} Failed to ${apt_get_install_package_variable} ${required_package%%:*}...\\n"
      check_unmet_dependencies
      broken_packages_check
      attempt_recover_broken_packages
      add_apt_option_no_install_recommends="true"; get_apt_options
      echo -e "${GRAY_R}#${RESET} Trying to ${apt_get_install_package_variable} ${required_package%%:*}..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" "${apt_downgrade_option[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${required_package}" 2>&1 | tee -a "${eus_dir}/logs/apt.log" > /tmp/EUS/apt/apt.log; then
        if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then
          echo -e "${GREEN}#${RESET} Successfully ${apt_get_install_package_variable_2} ${required_package%%:*}! \\n"; sleep 2
        else
          if [[ -z "${java_install_attempts}" ]]; then abort_reason="Failed to ${apt_get_install_package_variable} ${required_package%%:*}."; abort; else echo -e "${RED}#${RESET} Failed to ${apt_get_install_package_variable} ${required_package%%:*}...\\n"; fi
        fi
      fi
      get_apt_options
    fi
  fi
  unset required_package
}

unifi_required_packages() {
  if ! "$(which dpkg)" -l curl 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    if [[ "${installing_required_package}" != 'yes' && "${mongodb_upgrade_unifi_remove}" != 'true' ]]; then
      install_required_packages
    fi
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing curl..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install curl &>> "${eus_dir}/logs/required.log"; then
      echo -e "${RED}#${RESET} Failed to install curl in the first run...\\n"
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic) ]]; then repo_codename_argument="-security"; repo_component="main"; fi
        if [[ "${repo_codename}" =~ (disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main"; fi
      elif [[ "${repo_codename}" == "jessie" ]]; then
        repo_codename_argument="/updates"
        repo_component="main"
      elif [[ "${repo_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
      fi
      add_repositories
      required_package="curl"
      apt_get_install_package
    else
      echo -e "${GREEN}#${RESET} Successfully installed curl! \\n" && sleep 2
    fi
    set_curl_arguments
    get_repo_url
  fi
  if ! "$(which dpkg)" -l logrotate 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    if [[ "${installing_required_package}" != 'yes' && "${mongodb_upgrade_unifi_remove}" != 'true' ]]; then
      install_required_packages
    fi
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing logrotate..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install logrotate &>> "${eus_dir}/logs/required.log"; then
      echo -e "${RED}#${RESET} Failed to install logrotate in the first run...\\n"
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        repo_component="universe"
      elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
      fi
      add_repositories
      required_package="logrotate"
      apt_get_install_package
    else
      echo -e "${GREEN}#${RESET} Successfully installed logrotate! \\n" && sleep 2
    fi
  fi
}
if ! "$(which dpkg)" -l jq 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing jq..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install jq &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install jq in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      if [[ "${repo_codename}" =~ (bionic|cosmic|disco|eoan|focal|focal|groovy|hirsute|impish) ]]; then repo_component="main universe"; add_repositories; fi
      if [[ "${repo_codename}" =~ (jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main"; add_repositories; fi
      repo_codename_argument="-security"; repo_component="main universe"
    elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      if [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster) ]]; then repo_url_arguments="-security/"; repo_codename_argument="/updates"; repo_component="main"; add_repositories; fi
      if [[ "${repo_codename}" =~ (bullseye|bookworm|trixie|forky|unstable) ]]; then repo_url_arguments="-security/"; repo_codename_argument="-security"; repo_component="main"; add_repositories; fi
      repo_component="main"
    fi
    add_repositories
    required_package="jq"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed jq! \\n" && sleep 2
  fi
  set_curl_arguments
  create_eus_database
fi
unifi_required_packages
if [[ "${unifi_core_system}" != 'true' ]]; then
  if ! "$(which dpkg)" -l dirmngr 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    if [[ "${installing_required_package}" != 'yes' ]]; then
      install_required_packages
    fi
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing dirmngr..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install dirmngr &>> "${eus_dir}/logs/required.log"; then
      echo -e "${RED}#${RESET} Failed to install dirmngr in the first run...\\n"
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        repo_component="universe"
        add_repositories
        repo_component="main restricted"
      elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
      fi
      add_repositories
      required_package="dirmngr"
      apt_get_install_package
    else
      echo -e "${GREEN}#${RESET} Successfully installed dirmngr! \\n" && sleep 2
    fi
  fi
fi
if "$(which dpkg)" -l apt 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  apt_package_version="$(dpkg-query --showformat='${version}' --show apt 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)"
  if [[ "${apt_package_version::2}" -le "14" ]]; then 
    if ! "$(which dpkg)" -l apt-transport-https 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      check_dpkg_lock
      if [[ "${installing_required_package}" != 'yes' ]]; then install_required_packages; fi
      echo -e "${GRAY_R}#${RESET} Installing apt-transport-https..."
      if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install apt-transport-https &>> "${eus_dir}/logs/required.log"; then
        echo -e "${RED}#${RESET} Failed to install apt-transport-https in the first run...\\n"
        if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
          if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial) ]]; then repo_codename_argument="-security"; repo_component="main"; fi
          if [[ "${repo_codename}" =~ (bionic|cosmic) ]]; then repo_codename_argument="-security"; repo_component="main universe"; fi
          if [[ "${repo_codename}" =~ (disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main universe"; fi
        elif [[ "${repo_codename}" == "jessie" ]]; then
          repo_codename_argument="/updates"
          repo_component="main"
        elif [[ "${repo_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
          repo_component="main"
        fi
        add_repositories
        required_package="apt-transport-https"
        apt_get_install_package
      else
        echo -e "${GREEN}#${RESET} Successfully installed apt-transport-https! \\n" && sleep 2
      fi
      get_repo_url
    fi
  fi
fi
if ! "$(which dpkg)" -l psmisc 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing psmisc..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install psmisc &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install psmisc in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      if [[ "${repo_codename}" =~ (precise) ]]; then repo_codename_argument="-updates"; repo_component="main restricted"; fi
      if [[ "${repo_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmicdisco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="universe"; fi
    elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="psmisc"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed psmisc! \\n" && sleep 2
  fi
fi
if ! "$(which dpkg)" -l lsb-release 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing lsb-release..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install lsb-release &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install lsb-release in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      repo_component="main universe"
    elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="lsb-release"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed lsb-release! \\n" && sleep 2
  fi
fi
if ! "$(which dpkg)" -l gnupg 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then install_required_packages; fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing gnupg..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install gnupg &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install gnupg in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial) ]]; then repo_codename_argument="-security"; repo_component="main"; fi
      if [[ "${repo_codename}" =~ (bionic|cosmic) ]]; then repo_codename_argument="-security"; repo_component="main universe"; fi
      if [[ "${repo_codename}" =~ (disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main universe"; fi
    elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="gnupg"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed gnupg! \\n" && sleep 2
  fi
else
  if dmesg 2> /dev/null | grep -i gpg | grep -iq segfault; then
    gnupg_segfault_packages=("gnupg" "gnupg2" "libc6" "libreadline8" "libreadline-dev" "libslang2" "zlib1g" "libbz2-1.0" "libgcrypt20" "libsqlite3-0" "libassuan0" "libgpg-error0" "libm6" "libpthread-stubs0-dev" "libtinfo6")
    reinstall_gnupg_segfault_packages=()
    for gnupg_segfault_package in "${gnupg_segfault_packages[@]}"; do if "$(which dpkg)" -l "${gnupg_segfault_package}" &> /dev/null; then reinstall_gnupg_segfault_packages+=("${gnupg_segfault_package}"); fi; done
    if [[ "${#reinstall_gnupg_segfault_packages[@]}" -gt '0' ]]; then echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/gnupg-segfault-reinstall.log"; "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install --reinstall "${reinstall_gnupg_segfault_packages[@]}" &>> "${eus_dir}/logs/gnupg-segfault-reinstall.log"; fi
  fi
fi
if ! "$(which dpkg)" -l perl 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing perl..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install perl &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install perl in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic) ]]; then repo_codename_argument="-security"; repo_component="main"; fi
      if [[ "${repo_codename}" =~ (disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_component="main"; fi
    elif [[ "${repo_codename}" == "jessie" ]]; then
      repo_codename_argument="/updates"
      repo_component="main"
    elif [[ "${repo_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="perl"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed perl! \\n" && sleep 2
  fi
fi
if ! "$(which dpkg)" -l adduser 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing adduser..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install adduser &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install adduser in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      repo_component="universe"
    elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="adduser"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed adduser! \\n" && sleep 2
  fi
fi
if ! "$(which dpkg)" -l procps 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if [[ "${installing_required_package}" != 'yes' ]]; then
    install_required_packages
  fi
  check_dpkg_lock
  echo -e "${GRAY_R}#${RESET} Installing procps..."
  if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install procps &>> "${eus_dir}/logs/required.log"; then
    echo -e "${RED}#${RESET} Failed to install procps in the first run...\\n"
    if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then repo_codename_argument="-security"; repo_component="main"; fi
    elif [[ "${repo_codename}" == "jessie" ]]; then
      repo_codename_argument="/updates"
      repo_component="main"
    elif [[ "${repo_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      repo_component="main"
    fi
    add_repositories
    required_package="procps"
    apt_get_install_package
  else
    echo -e "${GREEN}#${RESET} Successfully installed procps! \\n" && sleep 2
  fi
fi
repackage_deb_file_required_package() {
  if ! "$(which dpkg)" -l zstd 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing zstd..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install zstd &>> "${eus_dir}/logs/required.log"; then
      echo -e "${RED}#${RESET} Failed to install zstd in the first run...\\n"
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish) ]]; then
        repo_codename_argument="-security"
        repo_component="main"
      elif [[ "${repo_codename}" =~ (jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        repo_component="main"
      elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
      fi
      add_repositories
      required_package="zstd"
      apt_get_install_package
    else
      echo -e "${GREEN}#${RESET} Successfully installed zstd! \\n" && sleep 2
    fi
  fi
  if ! "$(which dpkg)" -l binutils 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing binutils..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install binutils &>> "${eus_dir}/logs/required.log"; then
      echo -e "${RED}#${RESET} Failed to install binutils in the first run...\\n"
      if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
        repo_codename_argument="-security"
        repo_component="main"
      elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
      fi
      add_repositories
      required_package="binutils"
      apt_get_install_package
    else
      echo -e "${GREEN}#${RESET} Successfully installed binutils! \\n" && sleep 2
    fi
  fi
}

remove_older_mongodb_repositories() {
  echo -e "${GRAY_R}#${RESET} Checking for older MongoDB repository entries..."
  local found_entries="false"
  if [[ "${abort_mongodb_remove_older_mongodb_repositories}" == "true" ]]; then cp -r /etc/apt/sources.list* "/tmp/EUS/repositories/${mongodb_upgrade_date}" &> /dev/null; fi
  if [[ -e "/etc/apt/sources.list" ]] && grep -q "mongo" /etc/apt/sources.list; then
    if [[ "${remove_older_mongodb_repositories_message_1}" != 'true' ]]; then remove_older_mongodb_repositories_message_1="true"; echo -ne "${GRAY_R}#${RESET} Removing old repository entries for MongoDB..."; fi
    sed -i 's|^\(.*mongo.*\)|# \1|' /etc/apt/sources.list
    found_entries="true"
  fi
  while read -r file; do
    if [[ "${remove_older_mongodb_repositories_message_1}" != 'true' ]]; then remove_older_mongodb_repositories_message_1="true"; echo -ne "${GRAY_R}#${RESET} Removing old repository entries for MongoDB..."; fi
    if [[ "${file##*.}" == "sources" ]]; then
      entry_block_start_line="$(awk '{ lines[NR] = $0 } END { for (i = NR; i >= 1; i--) if (lines[i] ~ /mongo/) { for (j = i - 1; j >= 1; j--) if (lines[j] != "" && lines[j] !~ /^#/) { print j; exit } } }' "${file}")"
      entry_block_end_line="$(awk -v start_line="${entry_block_start_line}" '{ lines[NR] = $0 } END { for (k = start_line + 1; k <= NR; k++) if (lines[k] == "") { print k - 1; exit } print NR }' "${file}")"
      if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
      sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${file}" &>/dev/null
    elif [[ "${file##*.}" == "list" ]]; then
      sed -i 's|^\([^#]*mongo.*\)|# \1|' "${file}" 2> /dev/null
    fi
    if ! grep -qE '^\s*[^#]' "${file}"; then rm -f "${file}"; fi
    found_entries="true"
  done < <(find /etc/apt/sources.list.d/ \( -name "*.list" -o -name "*.sources" \) -exec grep -sril "^[^#]*mongo" {} +)
  if [[ "${found_entries}" == "true" ]]; then
    echo -e "\\r${GREEN}#${RESET} Successfully removed all older MongoDB repository entries! \\n"
  else
    echo -e "\\r${YELLOW}#${RESET} There were no older MongoDB Repository entries... \\n"
  fi
  unset remove_older_mongodb_repositories_message_1
}

remove_older_adoptium_repositories() {
  echo -e "${GRAY_R}#${RESET} Checking for older Adoptium repository entries..."
  local found_entries="false"
  if [[ -e "/etc/apt/sources.list" ]] && grep -q "packages.adoptium.net" /etc/apt/sources.list; then
    if [[ "${remove_older_adoptium_repositories_message_1}" != 'true' ]]; then remove_older_adoptium_repositories_message_1="true"; echo -ne "${GRAY_R}#${RESET} Removing old repository entries for Adoptium..."; fi
    sed -i 's|^\(.*packages.adoptium.net.*\)|# \1|' /etc/apt/sources.list
    found_entries="true"
  fi
  while read -r file; do
    if [[ "${remove_older_adoptium_repositories_message_1}" != 'true' ]]; then remove_older_adoptium_repositories_message_1="true"; echo -ne "${GRAY_R}#${RESET} Removing old repository entries for Adoptium..."; fi
    if [[ "${file##*.}" == "sources" ]]; then
      entry_block_start_line="$(awk '{ lines[NR] = $0 } END { for (i = NR; i >= 1; i--) if (lines[i] ~ /packages.adoptium.net/) { for (j = i - 1; j >= 1; j--) if (lines[j] != "" && lines[j] !~ /^#/) { print j; exit } } }' "${file}")"
      entry_block_end_line="$(awk -v start_line="${entry_block_start_line}" '{ lines[NR] = $0 } END { for (k = start_line + 1; k <= NR; k++) if (lines[k] == "") { print k - 1; exit } print NR }' "${file}")"
      if [[ -z "${entry_block_end_line}" ]]; then entry_block_end_line="${entry_block_start_line}"; fi
      sed -i "${entry_block_start_line},${entry_block_end_line}s/^\([^#]\)/# \1/" "${file}" &>/dev/null
    elif [[ "${file##*.}" == "list" ]]; then
      sed -i 's|^\([^#]*packages.adoptium.net.*\)|# \1|' "${file}" 2> /dev/null
    fi
    if ! grep -qE '^\s*[^#]' "${file}"; then rm -f "${file}"; fi
    found_entries="true"
  done < <(find /etc/apt/sources.list.d/ \( -name "*.list" -o -name "*.sources" \) -exec grep -sril "^[^#]*packages.adoptium.net" {} +)
  if [[ "${found_entries}" == "true" ]]; then
    echo -e "\\r${GREEN}#${RESET} Successfully removed all older Adoptium repository entries! \\n"
  else
    echo -e "\\r${YELLOW}#${RESET} There were no older Adoptium repository entries... \\n"
  fi
}

repackage_deb_file() {
  eus_tmp_directory_check
  repackage_deb_file_required_package
  repackage_deb_file_temp_dir="$(mktemp -d "${repackage_deb_name}_XXXXX" --tmpdir="${eus_tmp_directory_location}")"
  cd "${repackage_deb_file_temp_dir}" || return
  echo -e "${GRAY_R}#${RESET} Downloading ${repackage_deb_name}..."
  if apt-get download "${repackage_deb_name}""${repackage_deb_version}" &>> "${eus_dir}/logs/repackage-deb-files-download.log"; then
    echo -e "${GREEN}#${RESET} Successfully downloaded ${repackage_deb_name}! \\n"
  else
    abort_reason="Failed to download ${repackage_deb_name}."
    abort
  fi
  repackage_deb_file_name="$(find "${repackage_deb_file_temp_dir}" -name "${repackage_deb_name}*" -type f | sed 's/\.deb//g')"
  repackage_deb_file_name_message="$(basename "${repackage_deb_file_name}")"
  echo -e "${GRAY_R}#${RESET} Unpacking ${repackage_deb_file_name_message}.deb..."
  if ar x "${repackage_deb_file_name}.deb" &>> "${eus_dir}/logs/repackage-deb-files.log"; then
    echo -e "${GREEN}#${RESET} Successfully unpacked ${repackage_deb_file_name_message}.deb! \\n"
  else
    abort_reason="Failed to unpack ${repackage_deb_file_name_message}.deb."
    abort
  fi
  while read -r repackage_files; do
    echo -e "${GRAY_R}#${RESET} Decompressing and recompressing $(basename "${repackage_files}")..."
    if zstd -d < "${repackage_files}" | xz > "${repackage_files//zst/xz}"; then
      echo -e "${GREEN}#${RESET} Successfully decompressed $(basename "${repackage_files}") and recompressed it to $(basename "${repackage_files}" | sed 's/zst/xz/g')! \\n"
      rm --force "${repackage_files}" &> /dev/null
    else
      abort_reason="Failed to decompress $(basename "${repackage_files}") and recompress it to $(basename "${repackage_files}" | sed 's/zst/xz/g')."
      abort
    fi
  done < <(find "${repackage_deb_file_temp_dir}" -name "*.zst" -type f)
  echo -e "${GRAY_R}#${RESET} Repacking ${repackage_deb_file_name_message}.deb to ${repackage_deb_file_name_message}_repacked.deb..."
  if ar -m -c -a sdsd "${repackage_deb_file_name}"_repacked.deb "$(find "${repackage_deb_file_temp_dir}" -type f -name "debian-binary")" "$(find "${repackage_deb_file_temp_dir}" -type f -name "control.*")" "$(find "${repackage_deb_file_temp_dir}" -type f -name "data.*")" &>> "${eus_dir}/logs/repackage-deb-files.log"; then
    echo -e "${GREEN}#${RESET} Successfully repackaged ${repackage_deb_file_name_message}.deb to ${repackage_deb_file_name_message}_repacked.deb! \\n"
  else
    abort_reason="Failed to repackage ${repackage_deb_file_name_message}.deb to ${repackage_deb_file_name_message}_repacked.deb."
    abort
  fi
  while read -r cleanup_files; do
    rm --force "${cleanup_files}" &> /dev/null
  done < <(find "${repackage_deb_file_temp_dir}" -not -name "${repackage_deb_file_name_message}_repacked.deb" -type f)
  repackage_deb_file_location="$(find "${repackage_deb_file_temp_dir}" -name "${repackage_deb_file_name_message}_repacked.deb" -type f)"
  unset repackage_deb_name
  unset repackage_deb_version
}

multiple_attempt_to_install_package() {
  check_add_mongodb_repo_variable
  if [[ "${multiple_attempt_to_install_package_task}" == 'install' ]] || [[ -z "${multiple_attempt_to_install_package_task}" ]]; then
    multiple_attempt_to_install_package_message_1="Installing"
    multiple_attempt_to_install_package_message_2="Installed"
    multiple_attempt_to_install_package_message_3="Install"
  elif [[ "${multiple_attempt_to_install_package_task}" == 'downgrade' ]]; then
    multiple_attempt_to_install_package_message_1="Downgrading"
    multiple_attempt_to_install_package_message_2="Downgraded"
    multiple_attempt_to_install_package_message_3="Downgrade"
  fi
  attempt_to_install_package_attempts="0"
  if [[ -z "${multiple_attempt_to_install_package_attempts_max}" ]]; then multiple_attempt_to_install_package_attempts_max="4"; fi
  while [[ "${attempt_to_install_package_attempts}" -le "${multiple_attempt_to_install_package_attempts_max}" ]]; do
    if [[ -n "${original_multiple_attempt_to_install_package_version_with_equal_sign}" ]]; then multiple_attempt_to_install_package_version_with_equal_sign="${original_multiple_attempt_to_install_package_version_with_equal_sign}"; fi
    if [[ "${attempt_to_install_package_attempts}" == '1' ]]; then
      attempt_message="second"
    elif [[ "${attempt_to_install_package_attempts}" == '2' ]]; then
      check_unmet_dependencies
      broken_packages_check
      attempt_recover_broken_packages
      add_apt_option_no_install_recommends="true"; get_apt_options
      attempt_message="third"
    elif [[ "${attempt_to_install_package_attempts}" == '3' ]]; then
      attempt_message="fourth"
    elif [[ "${attempt_to_install_package_attempts}" == '4' ]]; then
      attempt_message="fifth"
    fi
    if [[ "${multiple_attempt_to_install_package_name}" =~ (mongodb-mongosh-shared-openssl11|mongodb-mongosh-shared-openssl3|mongodb-org-shell|mongodb-org-tools) ]]; then
      if [[ "${multiple_attempt_to_install_package_name}" == "mongodb-mongosh-shared-openssl11" ]]; then
        if ! "$(which dpkg)" -l libssl1.1 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && "$(which dpkg)" -l libssl3t64 libssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
          multiple_attempt_to_install_package_name="mongodb-mongosh-shared-openssl3"
        fi
      fi
      if [[ "${attempt_to_install_package_attempts}" == '1' ]]; then
        try_different_mongodb_repo="true"
      elif [[ "${attempt_to_install_package_attempts}" == '2' ]]; then
        try_http_mongodb_repo="true"
      fi
      if [[ "${ran_remove_older_mongodb_repositories}" != 'true' ]]; then ran_remove_older_mongodb_repositories="true"; remove_older_mongodb_repositories; fi
      add_mongodb_repo
      mongodb_package_libssl="${multiple_attempt_to_install_package_name}"
      mongodb_package_version_libssl="${multiple_attempt_to_install_package_version_with_equal_sign//=/}"
      libssl_installation_check
      if ! apt-cache policy "${multiple_attempt_to_install_package_name}" | tr '[:upper:]' '[:lower:]' | sed '1,/version table/d' | sed -e 's/500//g' -e 's/100//g' -e '/http/d' -e '/var/d' -e 's/*//g' -e 's/ //g' | grep -ioq "${multiple_attempt_to_install_package_version_with_equal_sign//=/}"; then
        attempt_new_version="$(echo "${multiple_attempt_to_install_package_version_with_equal_sign//=/}" | cut -d'.' -f1,2)"
        located_new_version="$(apt-cache policy "${multiple_attempt_to_install_package_name}" | tr '[:upper:]' '[:lower:]' | sed '1,/version table/d' | sed -e 's/500//g' -e 's/100//g' -e '/http/d' -e '/var/d' -e 's/*//g' -e 's/ //g' | grep -i "${attempt_new_version}" | head -n1)"
        if [[ "${located_new_version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then multiple_attempt_to_install_package_version_with_equal_sign="=${located_new_version}"; else original_multiple_attempt_to_install_package_version_with_equal_sign="${multiple_attempt_to_install_package_version_with_equal_sign}"; unset multiple_attempt_to_install_package_version_with_equal_sign; fi
      fi
    fi
    check_dpkg_lock
    if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
      attempt_message_1="for the ${attempt_message} time"
      attempt_message_2="in the ${attempt_message} run"
      echo -e "${GRAY_R}#${RESET} Attempting to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_1}..."
    else
      echo -e "${GRAY_R}#${RESET} ${multiple_attempt_to_install_package_message_1} ${multiple_attempt_to_install_package_name}..."
    fi
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${multiple_attempt_to_install_package_name}""${multiple_attempt_to_install_package_version_with_equal_sign}" &>> "${eus_dir}/logs/${multiple_attempt_to_install_package_log}.log"; then
      if tail -n20 "${eus_dir}/logs/${multiple_attempt_to_install_package_log}.log" | grep -iq "uses unknown compression for member .*zst"; then
        if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
          echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}...\\n"
        else
          echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name}...\\n"
        fi
        repackage_deb_name="${multiple_attempt_to_install_package_name}"
        repackage_deb_version="${multiple_attempt_to_install_package_version_with_equal_sign}"
        repackage_deb_file
        check_dpkg_lock
        if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
          echo -e "${GRAY_R}#${RESET} Attempting to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_1}..."
        else
          echo -e "${GRAY_R}#${RESET} ${multiple_attempt_to_install_package_message_1} ${multiple_attempt_to_install_package_name}..."
        fi
        if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${repackage_deb_file_location}" &>> "${eus_dir}/logs/${multiple_attempt_to_install_package_log}.log"; then
          if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
            echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}...\\n"
          else
            echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name}...\\n"
          fi
        else
          if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
            echo -e "${GREEN}#${RESET} Successfully $(echo "${multiple_attempt_to_install_package_message_2}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}! \\n"
          else
            echo -e "${GREEN}#${RESET} Successfully $(echo "${multiple_attempt_to_install_package_message_2}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name}! \\n"
          fi
        fi
      else
        if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
          echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}...\\n"
        else
          echo -e "${RED}#${RESET} Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name}...\\n"
        fi
      fi
    else
      if [[ "${attempt_to_install_package_attempts}" -ge '1' ]]; then
        echo -e "${GREEN}#${RESET} Successfully $(echo "${multiple_attempt_to_install_package_message_2}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}...\\n"
      else
        echo -e "${GREEN}#${RESET} Successfully $(echo "${multiple_attempt_to_install_package_message_2}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name}...\\n"
      fi
      break
    fi
    abort_reason="Failed to $(echo "${multiple_attempt_to_install_package_message_3}"| tr '[:upper:]' '[:lower:]') ${multiple_attempt_to_install_package_name} ${attempt_message_2}."
    abort_function_skip_reason="skip"
    if [[ "${attempt_to_install_package_attempts}" -ge "${multiple_attempt_to_install_package_attempts_max}" ]]; then abort; fi
    ((attempt_to_install_package_attempts=attempt_to_install_package_attempts+1))
    sleep 2
  done
  unset multiple_attempt_to_install_package_log
  unset multiple_attempt_to_install_package_task
  unset multiple_attempt_to_install_package_attempts_max
  unset multiple_attempt_to_install_package_name
  unset multiple_attempt_to_install_package_version_with_equal_sign
  unset original_multiple_attempt_to_install_package_version_with_equal_sign
  reverse_check_add_mongodb_repo_variable
  get_apt_options
}

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                                       UniFi Ignore Dependencies                                                                        #
#                                                                                                                                                                        #
##########################################################################################################################################################################

java_required_variables() {
  if [[ "${first_digit_unifi}" -gt '10' ]] || [[ "${first_digit_unifi}" == '10' && "${second_digit_unifi}" -ge "1" ]]; then
    required_java_version="openjdk-25"
    required_java_version_short="25"
  elif [[ "${first_digit_unifi}" -gt '9' ]] || [[ "${first_digit_unifi}" == '9' && "${second_digit_unifi}" -ge "0" ]]; then
    if apt-cache search --names-only "openjdk-21-jre-headless|temurin-21-jre" | awk '{print $1}' | grep -ioq "openjdk-21-jre-headless\\|temurin-21-jre"; then
      required_java_version="openjdk-21"
      required_java_version_short="21"
    else
      required_java_version="openjdk-17"
      required_java_version_short="17"
    fi
  elif [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge "5" ]]; then
    required_java_version="openjdk-17"
    required_java_version_short="17"
  elif [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" =~ (3|4) ]]; then
    required_java_version="openjdk-11"
    required_java_version_short="11"
  else
    required_java_version="openjdk-8"
    required_java_version_short="8"
  fi
  # Failed to instantiate [ch.qos.logback.classic.LoggerContext] issue with temurin-21-jre 21.0.7.0.0+6-0
  # Could not find or load main class com.ubnt.ace.Launcher issue with openjdk-21-jre-headless 21.0.7
  if [[ "${architecture}" == "arm64" && "${required_java_version_short}" == "21" ]]; then
    cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | grep -i '^model name' | cut -f 2 -d ":" | awk '{$1=$1}1')"
    if [[ -z "${cpu_model_name}" ]]; then cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | sed -n 's/^model name:[[:space:]]*//p')"; fi
    if [[ "${cpu_model_name}" =~ (cortex-a53) ]]; then
      if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-21-jre"; then
        temurin_21_version="$(dpkg-query --showformat='${version}' --show temurin-21-jre 2> /dev/null | sed -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      else
        temurin_21_version="$(apt-cache policy temurin-21-jre 2> /dev/null | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed -e 's/ //g' -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      fi
      temurin_21_candidate_version="$(apt-cache policy temurin-21-jre 2> /dev/null | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed -e 's/ //g' -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-21-jre-headless"; then
        openjdk_21_version="$(dpkg-query --showformat='${version}' --show openjdk-21-jre-headless 2> /dev/null | sed -e 's/+.*//g' -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      else
        openjdk_21_version="$(apt-cache policy openjdk-21-jre-headless 2> /dev/null | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed -e 's/ //g' -e 's/+.*//g' -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      fi
      openjdk_21_candidate_version="$(apt-cache policy openjdk-21-jre-headless 2> /dev/null | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed -e 's/ //g' -e 's/+.*//g' -e 's/.*://' -e 's/[^0-9.]//g' -e 's/\.//g')"
      if [[ "${temurin_21_version}" =~ (21070060) ]] || [[ "${temurin_21_candidate_version}" =~ (21070060) ]] || [[ "${openjdk_21_version}" =~ (2107) ]] || [[ "${openjdk_21_candidate_version}" =~ (2107) ]]; then
        required_java_version="openjdk-17"
        required_java_version_short="17"
      fi
    fi
  fi
}

ignore_unifi_package_dependencies() {
  if [[ -z "${required_java_version}" ]]; then
    if [[ -z "${first_digit_unifi}" && -n "${first_digit_current_unifi}" ]]; then first_digit_unifi="${first_digit_current_unifi}"; unifi_version_modified="true"; fi
    if [[ -z "${second_digit_unifi}" && -n "${second_digit_current_unifi}" ]]; then second_digit_unifi="${second_digit_current_unifi}"; unifi_version_modified="true"; fi
    if [[ -z "${third_digit_unifi}" && -n "${third_digit_current_unifi}" ]]; then third_digit_unifi="${third_digit_current_unifi}"; unifi_version_modified="true"; fi
    java_required_variables
    if [[ "${unifi_version_modified}" == 'true' ]]; then get_unifi_version; fi
  fi
  if [[ -f "/tmp/EUS/ignore-depends" ]]; then rm --force /tmp/EUS/ignore-depends &> /dev/null; fi
  if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -Eiq "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]"; then echo -e "mongodb-server" &>> /tmp/EUS/ignore-depends; fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -Eiq "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]"; then echo -e "mongodb-server" &>> /tmp/EUS/ignore-depends; fi
  if [[ "${first_digit_unifi}" -lt '8' ]]; then
    if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "${required_java_version}-jre-headless"; then echo -e "${required_java_version}-jre-headless" &>> /tmp/EUS/ignore-depends; fi
  fi
  if [[ -f /tmp/EUS/ignore-depends && -s /tmp/EUS/ignore-depends ]]; then IFS=" " read -r -a ignored_depends <<< "$(tr '\r\n' ',' < /tmp/EUS/ignore-depends | sed 's/.$//')"; rm --force /tmp/EUS/ignore-depends &> /dev/null; dpkg_ignore_depends_flag="--ignore-depends=${ignored_depends[*]}"; fi
}

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                                     UniFi deb Package modification                                                                     #
#                                                                                                                                                                        #
##########################################################################################################################################################################

unifi_deb_package_modification() {
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jdk"; then
    temurin_type="jdk"
    custom_unifi_deb_file_required="true"
  elif "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jre"; then
    temurin_type="jre"
    if [[ "${first_digit_unifi}" -lt '8' ]]; then
      custom_unifi_deb_file_required="true"
    elif [[ "${first_digit_unifi}" -ge '8' ]]; then
      custom_unifi_deb_file_required="false"
    fi
  fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -qi "${required_java_version}" | grep -v "openjdk-${required_java_version_short}-jre-headless\\|temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk"; then
    non_default_java_package="$("$(which dpkg)" -l | grep "^ii\\|^hi" | grep -i "${required_java_version}" | grep -v "openjdk-${required_java_version_short}-jre-headless\\|temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk" | awk '{print $2}' | head -n1)"
    if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -ioq "openjdk-${required_java_version_short}-jre-headless\\|temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk" && [[ -z "${non_default_java_package}" ]]; then custom_unifi_deb_file_required="true"; fi
  fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "${gr_mongod_name}"; then
    unifi_deb_package_modification_mongodb_package="${gr_mongod_name}"
    custom_unifi_deb_file_required="true"
    prevent_mongodb_org_server_install
  fi
  if [[ "${custom_unifi_deb_file_required}" == 'true' ]]; then
    if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?status" 2> /dev/null | jq -r '.availability' 2> /dev/null)" == "OK" ]]; then download_pre_build_deb_available="true"; fi
    if [[ -n "${unifi_deb_package_modification_mongodb_package}" && -n "${temurin_type}" ]]; then
      unifi_deb_package_modification_message_1="temurin-${required_java_version_short}-${temurin_type} and ${unifi_deb_package_modification_mongodb_package}"
      if [[ "${download_pre_build_deb_available}" == 'true' ]]; then
        pre_build_fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?mongodb=${unifi_deb_package_modification_mongodb_package}&java=temurin-${required_java_version_short}-${temurin_type}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        pre_build_fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?mongodb=${unifi_deb_package_modification_mongodb_package}&java=temurin-${required_java_version_short}-${temurin_type}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '.sha256sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
    elif [[ -n "${temurin_type}" ]]; then
      unifi_deb_package_modification_message_1="temurin-${required_java_version_short}-${temurin_type}"
      if [[ "${download_pre_build_deb_available}" == 'true' ]]; then
        pre_build_fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?java=temurin-${required_java_version_short}-${temurin_type}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        pre_build_fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?java=temurin-${required_java_version_short}-${temurin_type}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '.sha256sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
    elif [[ -n "${unifi_deb_package_modification_mongodb_package}" ]]; then
      unifi_deb_package_modification_message_1="${unifi_deb_package_modification_mongodb_package}"
      if [[ "${download_pre_build_deb_available}" == 'true' ]]; then
        pre_build_fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?mongodb=${unifi_deb_package_modification_mongodb_package}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        pre_build_fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?mongodb=${unifi_deb_package_modification_mongodb_package}&unifi-version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" | jq -r '.sha256sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
    elif [[ -n "${non_default_java_package}" ]]; then
      unifi_deb_package_modification_message_1="${non_default_java_package}"
    fi
    if [[ -n "${pre_build_fw_update_dl_link}" ]]; then
      gr_unifi_temp=""
      eus_tmp_deb_name="${unifi_deb_file_name}_${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}"
      eus_tmp_deb_var="gr_unifi_temp"
      eus_tmp_directory_check
      echo -e "$(date +%F-%T.%6N) | Downloading ${pre_build_fw_update_dl_link} to ${gr_unifi_temp}" &>> "${eus_dir}/logs/unifi-download.log"
      echo -e "${GRAY_R}#${RESET} Downloading UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} built for ${unifi_deb_package_modification_message_1}..."
      if curl "${nos_curl_argument[@]}" --output "$gr_unifi_temp" "${pre_build_fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
        if command -v sha256sum &> /dev/null; then
          if [[ "$(sha256sum "$gr_unifi_temp" | awk '{print $1}')" == "${pre_build_fw_update_dl_link_sha256sum}" ]]; then
            pre_build_download_failure="false"
          else
            if curl "${nos_curl_argument[@]}" --output "$gr_unifi_temp" "${pre_build_fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
              if [[ "$(sha256sum "$gr_unifi_temp" | awk '{print $1}')" == "${pre_build_fw_update_dl_link_sha256sum}" ]]; then
                pre_build_download_failure="false"
              fi
            fi
          fi
        elif command -v dpkg-deb &> /dev/null; then
          if ! dpkg-deb --info "${gr_unifi_temp}" &> /dev/null; then
            if curl "${nos_curl_argument[@]}" --output "$gr_unifi_temp" "${pre_build_fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
              if ! dpkg-deb --info "${gr_unifi_temp}" &> /dev/null; then
                echo -e "$(date +%F-%T.%6N) | The file downloaded via ${pre_build_fw_update_dl_link} was not a debian file format..." &>> "${eus_dir}/logs/unifi-download.log"
                pre_build_download_failure="false"
              fi
            fi
          fi
        fi
      fi
    fi
    if [[ "${pre_build_download_failure}" != 'false' ]] || [[ -z "${pre_build_fw_update_dl_link}" ]]; then
      if [[ "${pre_build_download_failure}" != 'false' ]]; then echo -e "${RED}#${RESET} Failed to download UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} built for ${unifi_deb_package_modification_message_1}! \\n${RED}#${RESET} The script will attempt to built it locally... \\n"; fi
      eus_temp_dir="$(mktemp -d --tmpdir="${eus_tmp_directory_location}" unifi.deb.XXX)"
      echo -e "${GRAY_R}#${RESET} This setup is using ${unifi_deb_package_modification_message_1}... Editing the UniFi Network Application dependencies..."
      echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"
      if dpkg-deb -x "${unifi_temp}" "${eus_temp_dir}" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then
        if dpkg-deb --control "${unifi_temp}" "${eus_temp_dir}/DEBIAN" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then
          if [[ -e "${eus_temp_dir}/DEBIAN/control" ]]; then
            current_state_unifi_deb="$(stat -c "%y" "${eus_temp_dir}/DEBIAN/control")"
            if [[ -n "${temurin_type}" ]] && ! grep -iq "temurin-${required_java_version_short}-${temurin_type}" "${eus_temp_dir}/DEBIAN/control"; then if sed -i "s/openjdk-${required_java_version_short}-jre-headless/temurin-${required_java_version_short}-${temurin_type}/g" "${eus_temp_dir}/DEBIAN/control" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then unifi_deb_package_modification_control_modified_success="true"; fi; fi
            if [[ -n "${non_default_java_package}" ]]; then if sed -i "s/openjdk-${required_java_version_short}-jre-headless/${non_default_java_package}/g" "${eus_temp_dir}/DEBIAN/control" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then unifi_deb_package_modification_control_modified_success="true"; fi; fi
            if [[ -n "${unifi_deb_package_modification_mongodb_package}" ]]; then if sed -i "s/mongodb-org-server/${unifi_deb_package_modification_mongodb_package}/g" "${eus_temp_dir}/DEBIAN/control" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then unifi_deb_package_modification_control_modified_success="true"; fi; fi
            if [[ "${unifi_deb_package_modification_control_modified_success}" == 'true' ]]; then
              echo -e "${GREEN}#${RESET} Successfully edited the dependencies of the UniFi Network Application deb file! \\n"
              if [[ "${current_state_unifi_deb}" != "$(stat -c "%y" "${eus_temp_dir}/DEBIAN/control")" ]]; then
                unifi_new_deb="$(basename "${unifi_temp}" .deb).new.deb"
                cat "${eus_temp_dir}/DEBIAN/control" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"
                echo -e "${GRAY_R}#${RESET} Building a new UniFi Network Application deb file... This may take a while..."
                if "$(which dpkg)" -b "${eus_temp_dir}" "${unifi_new_deb}" &>> "${eus_dir}/logs/unifi-custom-deb-file.log"; then
                  unifi_temp="${unifi_new_deb}"
                  echo -e "${GREEN}#${RESET} Successfully built a new UniFi Network Application deb file! \\n"
                else
                  echo -e "${RED}#${RESET} Failed to build a new UniFi Network Application deb file...\\n"
                fi
              else
                echo -e "${RED}#${RESET} Failed to edit the dependencies of the UniFi Network Application deb file...\\n"
              fi
            else
              echo -e "${RED}#${RESET} Failed to edit the dependencies of the UniFi Network Application deb file...\\n"
            fi
          else
            echo -e "${RED}#${RESET} Failed to detect the required files to edit the dependencies of the UniFi Network Application...\\n"
          fi
        else
          echo -e "${RED}#${RESET} Failed to unpack the current UniFi Network Application deb file...\\n"
        fi
      else
        echo -e "${RED}#${RESET} Failed to edit the dependencies of the UniFi Network Application deb file...\\n"
      fi
      rm -rf "${eus_temp_dir}" &> /dev/null
    else
      echo -e "${GREEN}#${RESET} Successfully downloaded UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} built for ${unifi_deb_package_modification_message_1}! \\n"
      unifi_temp="${gr_unifi_temp}"
    fi
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                    Network Application Tasks                                                                                    #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

stop_network_application() {
  echo -e "${GRAY_R}#${RESET} Stopping the Network Application..."
  if [[ "${limited_functionality}" == 'true' ]]; then
    if service unifi stop &>> "${eus_dir}/logs/mongodb-repair-task.log"; then echo -e "${GREEN}#${RESET} Successfully stopped the Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to stop the Network Application... \\n"; fi
  else
    if systemctl stop unifi &>> "${eus_dir}/logs/mongodb-repair-task.log"; then echo -e "${GREEN}#${RESET} Successfully stopped the Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to stop the Network Application... \\n"; fi
  fi
  if [[ -n "$(pgrep [m]ongod)" ]]; then
    echo -e "${GREEN}#${RESET} There are still some services using MongoDB...\\n"
    if kill "$(pgrep [m]ongod)" &> "${eus_dir}/logs/mongodb-repair-task.log"; then
      echo -e "${GREEN}#${RESET} Successfully killed the MongoDB process! \\n"
    else
      echo -e "${RED}#${RESET} Failed to kill MongoDB process! \\n"
    fi
  fi
}

start_network_application() {
  echo -e "${GRAY_R}#${RESET} Starting the Network Application..."
  if [[ "${limited_functionality}" == 'true' ]]; then
    if service unifi stop &>> "${eus_dir}/logs/mongodb-repair-task.log"; then echo -e "${GREEN}#${RESET} Successfully started the Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to start the Network Application... \\n"; fi
  else
    if systemctl stop unifi &>> "${eus_dir}/logs/mongodb-repair-task.log"; then echo -e "${GREEN}#${RESET} Successfully started the Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to start the Network Application... \\n"; fi
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                          MongoDB Tasks                                                                                          #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

# Removes unsupported options
mongodb_upgrade_system_propties() {
  unifi_data_directory="$(readlink -f /usr/lib/unifi/data)"
  system_properties="${unifi_data_directory}/system.properties"
  cp "${unifi_data_directory}/system.properties" "${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/system-properties.log"
  values_to_clear=( "--journalOptions" "--nssize" "--noprealloc" "--quota" "--quotaFiles" "--smallfiles" "--repairpath" "--replIndexPrefetch" )
  while IFS= read -r sp_line; do
    if [[ "${sp_line}" == unifi.db.extraargs=* ]]; then
      sp_args="${sp_line#unifi.db.extraargs=}"
      # shellcheck disable=SC2001
      for value in "${values_to_clear[@]}"; do sp_args="$(echo "${sp_args}" | sed "s/${value}[^ ]*//g")"; done
      # shellcheck disable=SC2001
      sp_args="$(echo "${sp_args}" | sed 's/--[a-zA-Z]*=[^ ]*//g')"
      sp_args="$(echo "${sp_args}" | xargs)"
      if [[ -z "${sp_args}" ]]; then continue; fi
      # shellcheck disable=SC2001
      sp_args="$(echo "${sp_args}" | sed 's/=/\\=/g')"
      sp_line="unifi.db.extraargs=${sp_args}"
    fi
    echo "${sp_line}"
  done < "${system_properties}" > "${system_properties}.tmp"
  mv "${system_properties}.tmp" "${system_properties}" &>> "${eus_dir}/logs/system-properties.log"
  sed -i '/^#.*unifi.db.nojournal/! s/^unifi.db.nojournal/# &/' "${system_properties}" &>> "${eus_dir}/logs/system-properties.log"
  if [[ -e "${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}" ]]; then
    if [[ "$(md5sum "${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}" | awk '{print $1}')" != "$(md5sum "${system_properties}" | awk '{print $1}')" ]]; then
      echo -e "$(date +%F-%T.%6N) | system.properties file was adjusted!" &>> "${eus_dir}/logs/system-properties.log"
      if [[ "$(command -v diff)" ]]; then echo -e "$(date +%F-%T.%6N) | difference between \"${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}\" and \"${system_properties}\"..." &>> "${eus_dir}/logs/system-properties.log"; diff "${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}" "${system_properties}" &>> "${eus_dir}/logs/system-properties.log"; fi
    fi
  fi
  chown -R "${unifi_database_location_user}":"${unifi_database_location_group}" "${system_properties}" "${unifi_data_directory}/system.properties.mongodb-upgrade-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/system-properties.log"
}

shutdown_mongodb() {
  echo -e "${GRAY_R}#${RESET} Shutting down the UniFi Network Application database..."
  if "$(which mongod)" --dbpath "${unifi_database_location}" --port 27117 --shutdown --verbose &> "${eus_dir}/logs/run-mongod-shutdown.log"; then
    echo -e "${GREEN}#${RESET} Successfully shutdown the UniFi Network Application database! \\n"
  else
    echo -e "${RED}#${RESET} Failed to shutdown the UniFi Network Application database... Trying to kill it...\\n"
    if ps -p "${eus_mongodb_process}" > /dev/null; then
      if kill -9 "${eus_mongodb_process}" &> "${eus_dir}/logs/run-mongod-pid-kill.log"; then
        echo -e "${GREEN}#${RESET} Successfully killed PID ${eus_mongodb_process}! \\n"
      else
        abort_reason="Failed to kill PID ${eus_mongodb_process}."
        abort
      fi
    else
      echo -e "${RED}#${RESET} PID ${eus_mongodb_process} does not exist...\\n"
    fi
  fi
}

start_unifi_database() {
  current_unifi_database_pid="$(pgrep -f "mongo.pid|mongod.pid")"
  current_unifi_database_pid_stop_attempt="0"
  current_unifi_database_pid_stop_attempt_round="0"
  if [[ -n "${current_unifi_database_pid}" ]]; then
    while [[ -n "$(ps -p "${current_unifi_database_pid}" -o pid=)" ]]; do
      if [[ "${current_unifi_database_pid_message}" != 'true' ]]; then current_unifi_database_pid_message="true"; echo -e "${YELLOW}#${RESET} Another process is already using the UniFi Network Application database...\\n${YELLOW}#${RESET} Attempting to stop the other process..."; fi
      if [[ "${current_unifi_database_pid_stop_attempt}" == "0" ]]; then systemctl stop unifi &>> "${eus_dir}/logs/shutting-down-unifi-database.log"; sleep 10; fi
      if [[ "${current_unifi_database_pid_stop_attempt}" == "1" ]]; then "$(which mongod)" --dbpath "${unifi_database_location}" --port 27117 --shutdown &>> "${eus_dir}/logs/shutting-down-unifi-database.log"; sleep 10; fi
      ((current_unifi_database_pid_stop_attempt=current_unifi_database_pid_stop_attempt+1))
      ((current_unifi_database_pid_stop_attempt_round=current_unifi_database_pid_stop_attempt_round+1))
      if [[ "${current_unifi_database_pid_stop_attempt}" == "1" ]]; then current_unifi_database_pid_stop_attempt="0"; fi
      if [[ "${current_unifi_database_pid_stop_attempt_round}" -ge "10" ]]; then ps axjf &> "/tmp/EUS/start-unifi-process-tree"; abort_reason="Unable to shutdown the UniFi Network database used by another process... Please reach out to Glenn R."; abort; fi
    done
    echo -e "${GREEN}#${RESET} Successfully stopped the process that was using the UniFi Network Application database! \\n"
    unset current_unifi_database_pid
    unset current_unifi_database_pid_message
  fi
  start_unifi_database_attempts="0"
  if [[ "${start_unifi_database_attempts}" -ge '1' ]]; then
    echo -e "${GRAY_R}#${RESET} Attempting to start the UniFi Network Application database..."
  else
    echo -e "${GRAY_R}#${RESET} Starting the UniFi Network Application database..."
  fi
  if [[ -e "/tmp/mongodb-27117.sock" ]]; then rm --force "/tmp/mongodb-27117.sock" &> /dev/null; fi
  if su -l "${unifi_database_location_user}" -s /bin/bash -c "$(which mongod) --dbpath '${unifi_database_location}' --port 27117 --bind_ip 127.0.0.1 --logpath '${unifi_logs_location}/eus-run-mongod-${start_unifi_database_task}.log' --logappend 2>&1 &" &>> "${eus_dir}/logs/starting-unifi-database.log"; then
  #if sudo -u unifi "$(which mongod)" --dbpath "${unifi_database_location}" --port 27117 --bind_ip 127.0.0.1 --logpath "${unifi_logs_location}/eus-run-mongod-import.log" --logappend & &>/dev/null; then
    sleep 6
    mongo_wait_initilize="0"
    until "${mongocommand}" --port 27117 --eval "print(\"waited for connection\")" &>> "${eus_dir}/logs/mongodb-initialize-waiting.log"; do
      if [[ -e "${unifi_logs_location}/eus-run-mongod-${start_unifi_database_task}.log" ]]; then if tail -n10 "${unifi_logs_location}/eus-run-mongod-${start_unifi_database_task}.log" | grep -ioq "address already in use"; then break; fi; fi
      ((mongo_wait_initilize=mongo_wait_initilize+1))
      echo -ne "\\r${YELLOW}#${RESET} Waiting for MongoDB to initialize... ${mongo_wait_initilize}/20"
      sleep 10
      if [[ "${mongo_wait_initilize}" -ge '20' ]]; then abort_reason="MongoDB did not respond within the set time frame... Please reach out to Glenn R."; if [[ "${start_unifi_database_task}" == 'import' ]]; then unifi_database_move_sucess="true"; mongodb_upgrade_import_failure="true"; shutdown_mongodb; fi; abort; fi
    done
    if [[ "${mongo_wait_initilize}" -gt '0' ]]; then echo -e ""; fi
    echo -e "${GREEN}#${RESET} Successfully started the UniFi Network Application database! \\n"
    sleep 3
    while read -r pid; do
      if ps -fp "${pid}" | grep -iq mongo; then
        eus_mongodb_process="${pid}"
      fi
    done < <(ps aux | awk '{print$1,$2}' | grep -i "${unifi_database_location_user}" | awk '{print$2}')
  else
    echo -e "${RED}#${RESET} Failed to start the UniFi Network Application database... \\n"
  fi
  if [[ -z "${eus_mongodb_process}" ]]; then
    ((start_unifi_database_attempts=start_unifi_database_attempts+1))
    if [[ "${start_unifi_database_attempts}" -ge "2" ]]; then
      abort_reason="variable start_unifi_database_attempts is great than 2 (${start_unifi_database_attempts})"
      abort_function_skip_reason="true"
      abort
    else
      start_unifi_database
    fi
  fi
}

repair_unifi_database() {
  echo -e "${GRAY_R}#${RESET} Attempting to repair the UniFi Network Application database..."
  if [[ "${mongodb_upgrade_started_success_value}" == 'true' ]]; then shutdown_mongodb; else stop_network_application; fi
  repair_unifi_database_journal="$(find "${unifi_database_location}" -name "journal" -type d | head -n1)"
  if [[ -d "${repair_unifi_database_journal}" && -n "${repair_unifi_database_journal}" ]]; then
    echo -e "${GRAY_R}#${RESET} Moving the database journal files to \"${repair_unifi_database_journal}-$(date +%Y%m%d_%H%M_%S%N)\"..."
    if mv -vi "${repair_unifi_database_journal}" "${repair_unifi_database_journal}-$(date +%Y%m%d_%H%M_%S%N)" &>> "${eus_dir}/logs/unifi-database-repair-move.log"; then
      echo -e "${GREEN}#${RESET} Successfully moved the database journal files to \"${repair_unifi_database_journal}-$(date +%Y%m%d_%H%M_%S%N)\"! \\n"
    else
      echo -e "${GREEN}#${RESET} Failed to move the database journal files to \"${repair_unifi_database_journal}-$(date +%Y%m%d_%H%M_%S%N)\"...\\n"
    fi
  fi
  echo -e "${GRAY_R}#${RESET} Repairing the UniFi Network Application database..."
  if "$(which mongod)" --dbpath "${unifi_database_location}" --logpath "${eus_dir}/logs/unifi-database-repair.log" --repair &>> "${eus_dir}/logs/unifi-database-repair-command.log"; then
    echo -e "${GREEN}#${RESET} Successfully repaired the UniFi Network Application database! \\n"
  else
    echo -e "${GREEN}#${RESET} Failed to repair the UniFi Network Application database...\\n"
  fi
  chown -R "${unifi_database_location_user}":"${unifi_database_location_group}" "${unifi_database_location}" &> /dev/null
  chown -R "${unifi_database_location_user}":"${unifi_database_location_group}" "${unifi_logs_location}" &> /dev/null
  sleep 3
  if [[ "${mongodb_upgrade_started_success_value}" == 'true' ]]; then start_unifi_database; else start_network_application; fi
}

mongodb_upgrade_space_check() {
  mongodb_upgrade_method="regular"
  free_space_kilobyte="$(df -k "${eus_dir}/" | awk '{print $4}' | tail -n1)"
  unifi_database_size_kilobyte="$(du -s "${unifi_database_location}" | awk '{print $1}')"
  if [[ "${free_space_kilobyte}" -lt "$((unifi_database_size_kilobyte*10/100 + unifi_database_size_kilobyte + unifi_database_size_kilobyte))" ]]; then
    if [[ "${unifi_database_location}" != "/usr/lib/unifi/data/db" ]] && [[ "${unifi_database_location}" != "/var/lib/unifi/db" ]]; then
      unifi_db_eus_dir="$(dirname "${unifi_database_location}")"
      free_space_kilobyte="$(df -k "${unifi_db_eus_dir}/" | awk '{print $4}' | tail -n1)"
      unifi_database_size_kilobyte="$(du -s "${unifi_database_location}" | awk '{print $1}')"
    fi
    if [[ "${free_space_kilobyte}" -lt "$((unifi_database_size_kilobyte*10/100 + unifi_database_size_kilobyte + unifi_database_size_kilobyte))" ]]; then
      header_red
      echo -e "${GRAY_R}#${RESET} Your UniFi Network Application database is $(du -sh "${unifi_database_location}" | awk '{print $1}') in size and you have $(df -H "${eus_dir}/" | awk '{print $4}' | tail -n1) of available space..."
      echo -e "${GRAY_R}#${RESET} The MongoDB Upgrade might fail due to not having enough space to export/import the database...\\n"
      if [[ "$(find "$(readlink -f /usr/lib/unifi/data/backup/autobackup/)" -maxdepth 1 -type f -name "*.unf" | wc -l)" -gt '5' ]] && [[ "${cleanup_backup_files_during_mongodb_upgrade_complete}" != 'true' ]]; then
        cleanup_backup_files_during_mongodb_upgrade="true"
        cleanup_backup_files_dir="$(readlink -f /usr/lib/unifi/data/backup/autobackup/)"
        cleanup_backup_files
        if [[ "${cleanup_backup_files_during_mongodb_upgrade_complete}" == 'true' ]]; then mongodb_upgrade_space_check; return; fi
      fi
      echo -e "${GRAY_R}#${RESET} How would you like to proceed with the MongoDB upgrade process?\\n"
      echo -e "\\n${GRAY_R}---${RESET}\\n"
      echo -e " [   ${WHITE_R}1 ${RESET}   ]  |  Regular method, with a higher chance of failure due to low disk space."
      echo -e " [   ${WHITE_R}2 ${RESET}   ]  |  No statistics method, with a lower chance of failure."
      echo -e " [   ${WHITE_R}3 ${RESET}   ]  |  I want to free up disk space before attempting again."
      echo -e "\\n"
      read -rp $'Your choice | \033[39m' choice
      case "$choice" in
         1) migrate_unifi_database_without_stats="false";;
         2) migrate_unifi_database_without_stats="true"; mongodb_upgrade_method="no statistics"; migrate_unifi_database_without_stats_message_1=", without statistics";;
         3) echo -e "${YELLOW}#${RESET} OK... Please free up disk space before running the MongoDB Upgrade again..."; cancel_script;;
	     *) header_red; echo -e "${GRAY_R}#${RESET} Option ${choice} is not a valid..."; sleep 3; mongodb_upgrade_space_check;;
      esac
    fi
  fi
  jq '.scripts["'"$script_name"'"].tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [.scripts["'"$script_name"'"].tasks["mongodb-upgrade ('"${mongodb_upgrade_date}"')"][0] + {"method":"'"${mongodb_upgrade_method}"'","free disk space":"'"${free_space_kilobyte}"'","database size":"'"${unifi_database_size_kilobyte}"'","unifi_db_eus_dir":"'"${unifi_db_eus_dir}"'"}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  eus_database_move
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                           JAVA Checks                                                                                           #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

adoptium_java() {
  if [[ "${os_codename}" =~ (wheezy|jessie|forky|lunar|impish|eoan|disco|cosmic|mantic) ]]; then
    if ! curl "${curl_argument[@]}" "https://packages.adoptium.net/artifactory/deb/dists/" | sed -e 's/<[^>]*>//g' -e '/^$/d' -e '/\/\//d' -e '/function/d' -e '/location/d' -e '/}/d' -e 's/\///g' -e '/Name/d' -e '/Index/d' -e '/\.\./d' -e '/Artifactory/d' | awk '{print $1}' | grep -iq "${os_codename}"; then
      if [[ "${os_codename}" =~ (jessie) ]]; then
        os_codename="wheezy"
        adoptium_adjusted_os_codename="true"
      elif [[ "${os_codename}" =~ (forky|unstable) ]]; then
        os_codename="bookworm"
        adoptium_adjusted_os_codename="true"
      elif [[ "${os_codename}" =~ (lunar|impish) ]]; then
        os_codename="jammy"
        adoptium_adjusted_os_codename="true"
      elif [[ "${os_codename}" =~ (eoan|disco|cosmic) ]]; then
        os_codename="focal"
        adoptium_adjusted_os_codename="true"
      elif [[ "${os_codename}" =~ (mantic) ]]; then
        os_codename="noble"
        adoptium_adjusted_os_codename="true"
      fi
    fi
  fi
  remove_older_adoptium_repositories
  if curl "${curl_argument[@]}" "https://packages.adoptium.net/artifactory/deb/dists/" | sed -e 's/<[^>]*>//g' -e '/^$/d' -e '/\/\//d' -e '/function/d' -e '/location/d' -e '/}/d' -e 's/\///g' -e '/Name/d' -e '/Index/d' -e '/\.\./d' -e '/Artifactory/d' | awk '{print $1}' | grep -iq "${os_codename}"; then
    echo -e "${GRAY_R}#${RESET} Adding the key for adoptium packages..."
    aptkey_depreciated
    if [[ "${apt_key_deprecated}" == 'true' ]]; then
      echo -e "$(date +%F-%T.%6N) | packages.adoptium.net repository key.\\n" &>> "${eus_dir}/logs/repository-keys.log"
      curl "${curl_argument[@]}" -fSL "https://packages.adoptium.net/artifactory/api/gpg/key/public" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | gpg -o "/etc/apt/keyrings/packages-adoptium.gpg" --dearmor --yes &> /dev/null
      adoptium_pipe_status=( "${PIPESTATUS[@]}" )
      adoptium_curl_exit_status="${adoptium_pipe_status[0]}"
      adoptium_gpg_exit_status="${adoptium_pipe_status[2]}"
      if [[ "${adoptium_curl_exit_status}" -eq "0" && "${adoptium_gpg_exit_status}" -eq "0" && -s "/etc/apt/keyrings/packages-adoptium.gpg" ]]; then
        echo -e "${GREEN}#${RESET} Successfully added the key for adoptium packages! \\n"; signed_by_value_adoptium="signed-by=/etc/apt/keyrings/packages-adoptium.gpg"; deb822_signed_by_value="\nSigned-By: /etc/apt/keyrings/packages-adoptium.gpg"
        repository_key_location="/etc/apt/keyrings/packages-adoptium.gpg"; check_repository_key_permissions
      else
        if [[ "${adoptium_curl_exit_status}" -ne "0" ]]; then
          abort_reason="Failed to fetch the key for adoptium packages."
        else
          abort_reason="Failed to add the key for adoptium packages."
        fi
        abort
      fi
    else
      echo -e "$(date +%F-%T.%6N) | packages.adoptium.net repository key.\\n" &>> "${eus_dir}/logs/repository-keys.log"
      curl "${curl_argument[@]}" -fSL "https://packages.adoptium.net/artifactory/api/gpg/key/public" 2>&1 | tee -a "${eus_dir}/logs/repository-keys.log" | apt-key add - &> /dev/null
      adoptium_pipe_status=( "${PIPESTATUS[@]}" )
      adoptium_curl_exit_status="${adoptium_pipe_status[0]}"
      adoptium_apt_key_exit_status="${adoptium_pipe_status[2]}"
      if [[ "${adoptium_curl_exit_status}" -eq "0" && "${adoptium_apt_key_exit_status}" -eq "0" ]]; then
        echo -e "${GREEN}#${RESET} Successfully added the key for adoptium packages! \\n"
      else
        if [[ "${adoptium_curl_exit_status}" -ne "0" ]]; then
          abort_reason="Failed to fetch the key for adoptium packages."
        else
          abort_reason="Failed to add the key for adoptium packages."
        fi
        abort
      fi
    fi
    echo -e "${GRAY_R}#${RESET} Adding the adoptium packages repository..."
    if [[ "${use_deb822_format}" == 'true' ]]; then
      # DEB822 format
      adoptium_repo_entry="Types: deb\nURIs: ${http_or_https}://packages.adoptium.net/artifactory/deb\nSuites: ${os_codename}\nComponents: main${deb822_signed_by_value}"
    else
      # Traditional format
      adoptium_repo_entry="deb [ ${signed_by_value_adoptium} ] ${http_or_https}://packages.adoptium.net/artifactory/deb ${os_codename} main"
    fi
    if echo -e "${adoptium_repo_entry}" > "/etc/apt/sources.list.d/glennr-packages-adoptium.${source_file_format}"; then
      echo -e "${GREEN}#${RESET} Successfully added the adoptium packages repository!\\n" && sleep 2
    else
      abort_reason="Failed to add the adoptium packages repository."
      abort
    fi
    check_default_repositories
    if [[ "${os_codename}" =~ (wheezy|jessie|stretch) ]]; then
      repo_codename="buster"
      repo_component="main"
      get_repo_url
      add_repositories
      get_distro
    fi
    repo_component="main"
    get_repo_url
    add_repositories
    run_apt_get_update_with_sha1_fallback
  else
    { echo "# Could not find \"${os_codename}\" on https://packages.adoptium.net/artifactory/deb/dists/"; echo "# List of what was found:"; curl "${curl_argument[@]}" "https://packages.adoptium.net/artifactory/deb/dists/" | sed -e 's/<[^>]*>//g' -e '/^$/d' -e '/\/\//d' -e '/function/d' -e '/location/d' -e '/}/d' -e 's/\///g' -e '/Name/d' -e '/Index/d' -e '/\.\./d' -e '/Artifactory/d' | awk '{print $1}'; } &>> "${eus_dir}/logs/adoptium.log"
  fi
  if [[ "${adoptium_adjusted_os_codename}" == 'true' ]]; then get_distro; fi
}

openjdk_java() {
  if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic) ]]; then
    if [[ "${architecture}" =~ (amd64|i386) ]]; then
      repo_url="http://ppa.launchpad.net/openjdk-r/ppa/ubuntu"
      repo_component="main"
      repo_key="EB9B1D8886F44E2A"
      repo_key_name="openjdk-ppa"
    else
      repo_url="${http_or_https}://ports.ubuntu.com"
      repo_codename_argument="-security"
      repo_component="main universe"
    fi
    add_repositories
  elif [[ "${repo_codename}" =~ (disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
    if [[ "${architecture}" =~ (amd64|i386) ]]; then
      get_repo_url_security_url="true"
      get_repo_url
      repo_codename_argument="-security"
      repo_component="main universe"
    else
      repo_url="${http_or_https}://ports.ubuntu.com"
      repo_codename_argument="-security"
      repo_component="main universe"
    fi
    add_repositories
    repo_component="main"
    unset repo_codename_argument
    get_repo_url
    add_repositories
  elif [[ "${os_codename}" == "jessie" ]]; then
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} ${openjdk_variable} ${required_java_version}-jre-headless..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install -t jessie-backports "${required_java_version}-jre-headless" &>> "${eus_dir}/logs/apt.log" || [[ "${old_openjdk_version}" == 'true' ]]; then
      echo -e "${RED}#${RESET} Failed to ${openjdk_variable_3} ${required_java_version}-jre-headless in the first run...\\n"
      if [[ "$(find /etc/apt/ -name "*.list" -type f -print0 | xargs -0 cat | grep -P -c "^deb http[s]*://archive.debian.org/debian jessie-backports main")" -eq "0" ]]; then
        echo "deb ${http_or_https}://archive.debian.org/debian jessie-backports main" >>/etc/apt/sources.list.d/glennr-install-script.list || abort
        locate_http_proxy
        if [[ -n "$http_proxy" ]]; then
          apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --keyserver-options http-proxy="${http_proxy}" --recv-keys 8B48AD6246925553 7638D0442B90D010 || abort
        elif [[ -f /etc/apt/apt.conf ]]; then
          apt_http_proxy="$(grep "http.*Proxy" /etc/apt/apt.conf | awk '{print $2}' | sed 's/[";]//g')"
          if [[ -n "${apt_http_proxy}" ]]; then
            apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --keyserver-options http-proxy="${apt_http_proxy}" --recv-keys 8B48AD6246925553 7638D0442B90D010 || abort
          fi
        else
          apt-key adv --keyserver hkp://keyserver.ubuntu.com:80 --recv 8B48AD6246925553 7638D0442B90D010 || abort
        fi
        echo -e "${GRAY_R}#${RESET} Running apt-get update..."
        required_package="${required_java_version}-jre-headless"
        if apt-get update -o Acquire::Check-Valid-Until="false" &> /dev/null; then echo -e "${GREEN}#${RESET} Successfully ran apt-get update! \\n"; else abort_reason="Failed to ran apt-get update."; abort; fi
        echo -e "\\n------- ${required_package} installation ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/apt.log"
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install -t jessie-backports "${required_java_version}-jre-headless" &>> "${eus_dir}/logs/apt.log"; then echo -e "${GREEN}#${RESET} Successfully installed ${required_package}! \\n" && sleep 2; else abort_reason="Failed to install ${required_package}."; abort; fi
        sed -i '/jessie-backports/d' /etc/apt/sources.list.d/glennr-install-script.list
        unset required_package
      fi
    fi
  elif [[ "${repo_codename}" =~ (stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
    if [[ "${required_java_version}" == "openjdk-8" ]]; then
      repo_codename="stretch"
      repo_component="main"
      get_repo_url
      add_repositories
    elif [[ "${required_java_version}" =~ (openjdk-11|openjdk-17) ]]; then
      if [[ "${repo_codename}" =~ (stretch|buster) ]] && [[ "${required_java_version}" =~ (openjdk-11) ]]; then repo_codename="bullseye"; fi
      if [[ "${repo_codename}" =~ (bookworm|trixie|forky|unstable) ]] && [[ "${required_java_version}" =~ (openjdk-11) ]]; then repo_codename="unstable"; fi
      if [[ "${repo_codename}" =~ (trixie|forky|unstable) ]] && [[ "${required_java_version}" =~ (openjdk-17) ]]; then repo_codename="bookworm"; fi
      if [[ "${repo_codename}" =~ (stretch|buster) ]] && [[ "${required_java_version}" =~ (openjdk-17) ]]; then repo_codename="bullseye"; fi
      repo_component="main"
      get_repo_url
      add_repositories
    fi
  fi
}

unifi_dependencies_check() {
  if [[ "${required_java_version}" == "openjdk-8" ]]; then
    unifi_dependencies_list=( "binutils" "ca-certificates-java" "java-common" "jsvc" "libcommons-daemon-java" "libcap2" )
  else
    unifi_dependencies_list=( "binutils" "ca-certificates-java" "java-common" "libcap2" )
  fi
  for unifi_dependency in "${unifi_dependencies_list[@]}"; do
    if ! "$(which dpkg)" -l "${unifi_dependency}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      if [[ "${unifi_dependencies_mesasge}" != 'true' ]]; then header; echo -e "${GRAY_R}#${RESET} Preparing installation of the UniFi Network Application dependencies...\\n"; sleep 2; unifi_dependencies_mesasge="true"; fi
      echo -e "\\n------- UniFi Dependecy \"${unifi_dependency}\" installation ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/apt.log"
      if ! apt-cache search --names-only ^"${unifi_dependency}" | awk '{print $1}' | grep -ioq "${unifi_dependency}"; then
        get_repo_url
        if [[ "${repo_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking) ]]; then
          repo_component="main universe"
        elif [[ "${repo_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
          repo_component="main"
        fi
        add_repositories
      fi
      required_package="${unifi_dependency}"
      apt_get_install_package
    fi
  done
}

available_java_packages_check() {
  if apt-cache search --names-only ^"openjdk-${required_java_version_short}-jre-headless" | grep -ioq "openjdk-${required_java_version_short}-jre-headless"; then openjdk_available="true"; else unset openjdk_available; fi
  if apt-cache search --names-only ^"temurin-${required_java_version_short}-jre|temurin-${required_java_version_short}-jdk" | grep -ioq "temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk"; then temurin_available="true"; else unset temurin_available; fi
  if [[ "${temurin_available}" != 'true' && "${required_java_version_short}" =~ (25) ]]; then
    add_glennr_repo "temurin" "${required_java_version_short}"
    if apt-cache search --names-only ^"temurin-${required_java_version_short}-jre|temurin-${required_java_version_short}-jdk" | grep -ioq "temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk"; then temurin_available="true"; else unset temurin_available; fi
  fi
}

update_ca_certificates() {
  if [[ "${update_ca_certificates_ran}" == "true" ]]; then return 0; fi
  echo -e "${GRAY_R}#${RESET} Updating the ca-certificates..."
  rm -f /etc/ssl/certs/java/cacerts 2> /dev/null
  if ! update-ca-certificates -f &> /dev/null; then
    echo -e "${RED}#${RESET} Failed to update the ca-certificates...\n"; sleep 3; return 1
  fi
  echo -e "${GREEN}#${RESET} Successfully updated the ca-certificates\n"
  sleep 3
  mkdir -p /etc/ssl/certs/java || {
    echo -e "${RED}#${RESET} Failed to create /etc/ssl/certs/java\n"; sleep 3; return 1
  }
  if [[ -x "/usr/bin/printf" ]]; then
    /usr/bin/printf '\xfe\xed\xfe\xed\x00\x00\x00\x02\x00\x00\x00\x00\xe2\x68\x6e\x45\xfb\x43\xdf\xa4\xd9\x92\xdd\x41\xce\xb6\xb2\x1c\x63\x30\xd7\x92' > /etc/ssl/certs/java/cacerts || {
      echo -e "${RED}#${RESET} Failed to write Java cacerts placeholder\n"; sleep 3; return 1
    }
  fi
  if [[ -x "/var/lib/dpkg/info/ca-certificates-java.postinst" ]]; then /var/lib/dpkg/info/ca-certificates-java.postinst configure &> /dev/null; fi
  update_ca_certificates_ran="true"
  return 0
}

java_home_check() {
  if [[ -z "${required_java_version_short}" ]]; then java_required_variables; fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}\\|temurin-${required_java_version_short}"; then
    java_readlink="$(readlink -f "$( command -v java )" | sed "s:/bin/.*$::")"
    if ! echo "${java_readlink}" | grep -ioq "${required_java_version_short}"; then java_readlink="$(update-java-alternatives --list | grep "${required_java_version_short}" | awk '{print $3}' | head -n1)"; fi
    java_home_location="JAVA_HOME=${java_readlink}"
    current_java_home="$(grep -si "^JAVA_HOME" /etc/default/unifi)"
    if [[ -n "${java_home_location}" ]]; then
      if [[ "${current_java_home}" != "${java_home_location}" ]]; then
        if [[ -e "/etc/default/unifi" ]]; then sed -i '/JAVA_HOME/d' /etc/default/unifi; fi
        echo "${java_home_location}" >> /etc/default/unifi
      fi
    fi
    current_java_home="$(grep -si "^JAVA_HOME" /etc/environment)"
    if [[ -n "${java_home_location}" ]]; then
      if [[ "${current_java_home}" != "${java_home_location}" ]]; then
        if [[ -e "/etc/default/unifi" ]]; then sed -i 's/^JAVA_HOME/#JAVA_HOME/' /etc/environment; fi
        echo "${java_home_location}" >> /etc/environment
        # shellcheck disable=SC1091
        source /etc/environment
      fi
    fi
  fi
}

java_cleanup_not_required_versions() {
  get_unifi_version
  java_required_variables
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}"; then
    required_java_version_installed="true"
  fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -i "openjdk-.*-\\|oracle-java.*\\|temurin-.*-" | grep -vq "openjdk-${required_java_version_short}\\|oracle-java${required_java_version_short}\\|openjdk-${required_java_version_short}\\|temurin-${required_java_version_short}"; then
    unsupported_java_version_installed="true"
  fi
  if [[ "${required_java_version_installed}" == 'true' && "${unsupported_java_version_installed}" == 'true' && "${script_option_skip}" != 'true' && "${unifi_core_system}" != 'true' ]]; then
    header_red
    echo -e "${GRAY_R}#${RESET} Unsupported JAVA version(s) are detected, do you want to uninstall them?"
    echo -e "${GRAY_R}#${RESET} This may remove packages that depend on these java versions."
    read -rp $'\033[39m#\033[0m Do you want to proceed with uninstalling the unsupported JAVA version(s)? (y/N) ' yes_no
    case "$yes_no" in
         [Yy]*)
            header
            while read -r java_package; do
              echo -e "${GRAY_R}#${RESET} Removing ${java_package}..."
              if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' remove "${java_package}" &>> "${eus_dir}/logs/java-uninstall.log"; then
                echo -e "${GREEN}#${RESET} Successfully removed ${java_package}! \\n"
              else
                echo -e "${RED}#${RESET} Successfully removed ${java_package}... \\n"
              fi
            done < <("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -i "openjdk-.*-\\|oracle-java.*\\|temurin-.*-" | grep -v "openjdk-${required_java_version_short}\\|oracle-java${required_java_version_short}\\|openjdk-${required_java_version_short}\\|temurin-${required_java_version_short}" | awk '{print $2}' | sed 's/:.*//')
            sleep 3;;
         *) ;;
    esac
  fi
}

java_configure_default() {
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}\\|temurin-${required_java_version_short}"; then
    update_java_alternatives="$(update-java-alternatives --list | grep "^java-1.${required_java_version_short}.*openjdk\\|temurin-${required_java_version_short}" | awk '{print $1}' | head -n1)"
    if [[ -n "${update_java_alternatives}" ]]; then
      update-java-alternatives --set "${update_java_alternatives}" &> /dev/null
    fi
    update_alternatives="$(update-alternatives --list java | grep "java-${required_java_version_short}-openjdk\\|temurin-${required_java_version_short}" | awk '{print $1}' | head -n1)"
    if [[ -n "${update_alternatives}" ]]; then
      update-alternatives --set java "${update_alternatives}" &> /dev/null
    fi
    header
    update_ca_certificates
  fi
}

java_install_check() {
  java_required_variables
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-8"; then
    openjdk_version="$("$(which dpkg)" -l | grep "^ii\\|^hi" | grep "openjdk-8" | awk '{print $3}' | grep "^8u" | sed 's/-.*//g' | sed 's/8u//g' | grep -o '[[:digit:]]*' | sort -V | tail -n 1)"
    if [[ "${openjdk_version}" -lt '131' && "${required_java_version}" == "openjdk-8" ]]; then old_openjdk_version="true"; fi
  fi
  if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jdk"; then
    if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jre"; then
      if apt-cache search --names-only "^temurin-${required_java_version_short}-jre" | grep -ioq "temurin-${required_java_version_short}-jre"; then
        temurin_jdk_to_jre="true"
      fi
    fi
  fi
  if [[ -n "$(dpkg --print-foreign-architectures)" ]]; then if ! dpkg-query --show --showformat='${Package}:${Architecture}\n' | grep -iq "openjdk-${required_java_version_short}.*:${architecture}\\|temurin-${required_java_version_short}.*:${architecture}"; then incorrect_architecture_java="true"; java_architecture_flag=":${architecture}"; fi; fi
  if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}\\|temurin-${required_java_version_short}" || [[ "${incorrect_architecture_java}" == 'true' ]] || [[ "${old_openjdk_version}" == 'true' ]] || [[ "${temurin_jdk_to_jre}" == 'true' ]]; then
    if [[ "${old_openjdk_version}" == 'true' ]]; then
      header_red
      echo -e "${RED}#${RESET} OpenJDK ${required_java_version_short} is to old...\\n" && sleep 2
      openjdk_variable="Updating"; openjdk_variable_3="Update"
    else
      header
      echo -e "${GREEN}#${RESET} Preparing OpenJDK/Temurin ${required_java_version_short} installation...\\n" && sleep 2
      openjdk_variable="Installing"; openjdk_variable_3="Install"
    fi
    openjdk_java
    if [[ "${unifi_core_system}" != 'true' ]]; then adoptium_java; fi
    run_apt_get_update_with_sha1_fallback
    available_java_packages_check
    java_install_attempts="$(apt-cache search --names-only ^"openjdk-${required_java_version_short}-jre-headless|temurin-${required_java_version_short}-jre|temurin-${required_java_version_short}-jdk" | awk '{print $1}' | wc -l)"
    until [[ "${java_install_attempts}" == "0" ]]; do
      if [[ "${openjdk_available}" == "true" && "${openjdk_attempted}" != 'true' ]]; then
        required_package="openjdk-${required_java_version_short}-jre-headless${java_architecture_flag}"; apt_get_install_package; openjdk_attempted="true"
        if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}-jre-headless"; then break; fi
      fi
      if [[ "${temurin_available}" == "true" ]]; then
        if apt-cache search --names-only ^"temurin-${required_java_version_short}-jre" | grep -ioq "temurin-${required_java_version_short}-jre" && [[ "${temurin_jre_attempted}" != 'true' ]]; then
          required_package="temurin-${required_java_version_short}-jre${java_architecture_flag}"; apt_get_install_package; temurin_jre_attempted="true"
          if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jre"; then break; fi
        elif apt-cache search --names-only ^"temurin-${required_java_version_short}-jdk" | grep -ioq "temurin-${required_java_version_short}-jdk" && [[ "${temurin_jdk_attempted}" != 'true' ]]; then
          required_package="temurin-${required_java_version_short}-jdk${java_architecture_flag}"; apt_get_install_package; temurin_jdk_attempted="true"
          if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jdk"; then break; fi
        fi
      fi
      ((java_install_attempts=java_install_attempts-1))
    done
    if ! "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "openjdk-${required_java_version_short}-jre-headless\\|temurin-${required_java_version_short}-jre\\|temurin-${required_java_version_short}-jdk"; then abort_reason="Failed to install the required java version."; abort; fi
    unset java_install_attempts
    if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jre" && "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "temurin-${required_java_version_short}-jdk"; then
      echo -e "${GRAY_R}#${RESET} Removing temurin-${required_java_version_short}-jdk..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg6::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' remove "temurin-${required_java_version_short}-jdk" &>> "${eus_dir}/logs/temurin-jdk-remove.log"; then
        echo -e "${GREEN}#${RESET} Successfully removed temurin-${required_java_version_short}-jdk! \\n"
      else
        echo -e "${RED}#${RESET} Failed to remove temurin-${required_java_version_short}-jdk... \\n"
      fi
    fi
  else
    header
    echo -e "${GREEN}#${RESET} Preparing OpenJDK/Temurin ${required_java_version_short} installation..."
    echo -e "${GRAY_R}#${RESET} OpenJDK/Temurin ${required_java_version_short} is already installed! \\n"
  fi
  sleep 3
  java_configure_default
  java_home_check
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                             libssl                                                                                              #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

libssl_set_archive_bases() {
  if [[ "${architecture}" =~ (amd64|i386) ]]; then
    libssl_archive_base="${http_or_https}://archive.ubuntu.com/ubuntu"
    libssl_security_base="${http_or_https}://security.ubuntu.com/ubuntu"
  else
    libssl_archive_base="${http_or_https}://ports.ubuntu.com/ubuntu-ports"
    libssl_security_base="${libssl_archive_base}"
  fi
}

libssl_package_urls() {
  local suite base other_base index_tmp ext index_url filename index_data
  if [[ -n "${libssl_package_name}" ]]; then
    libssl_set_archive_bases
    if ! index_tmp="$(mktemp --tmpdir=/tmp "libssl-index_XXXXX")"; then return 1; fi
    for suite in ${libssl_index_suites}; do
      if [[ "${suite}" == *"-security" ]]; then base="${libssl_security_base}"; other_base="${libssl_archive_base}"; else base="${libssl_archive_base}"; other_base="${libssl_security_base}"; fi
      for base in "${base}" "${other_base}"; do
        for ext in xz gz; do
          if [[ "${ext}" == 'xz' ]] && ! command -v xz &> /dev/null; then continue; fi
          index_url="${base}/dists/${suite}/main/binary-${architecture}/Packages.${ext}"
          if curl "${curl_argument[@]}" --fail --output "${index_tmp}" "${index_url}" &>> "${eus_dir}/logs/libssl.log" && [[ -s "${index_tmp}" ]]; then
            if [[ "${ext}" == 'xz' ]]; then index_data="$(xz -dc "${index_tmp}" 2>> "${eus_dir}/logs/libssl.log")"; else index_data="$(gzip -dc "${index_tmp}" 2>> "${eus_dir}/logs/libssl.log")"; fi
            filename="$(awk -v pkg="${libssl_package_name}" '$0 == "Package: " pkg {found=1; next} /^$/ {found=0} found && /^Filename: / {print $2; found=0}' <<< "${index_data}")"
            if [[ -n "${filename}" ]]; then echo -e "$(date +%F-%T.%6N) | ${index_url} resolved ${libssl_package_name} to ${filename}" &>> "${eus_dir}/logs/libssl.log"; echo "${base}/${filename}"; break 2; fi
          fi
          echo -e "$(date +%F-%T.%6N) | Failed to resolve ${libssl_package_name} via ${index_url}" &>> "${eus_dir}/logs/libssl.log"
        done
      done
    done | awk '!seen[$0]++'
    rm --force "${index_tmp}" &> /dev/null
  else
    while read -r filename; do
      echo "${libssl_repo_url}/pool/main/o/${libssl_url_arg}/${filename}"
    done < <(curl "${curl_argument[@]}" "${libssl_repo_url}/pool/main/o/${libssl_url_arg}/?C=M;O=D" | grep -Eaio "${libssl_grep_arg}" | cut -d'"' -f1)
  fi
}

libssl_installation() {
  echo -e "${GRAY_R}#${RESET} Downloading libssl..."
  while read -r libssl_package; do
    libssl_package_empty="false"
    if ! libssl_temp="$(mktemp --tmpdir=/tmp "libssl${libssl_version}_XXXXX.deb")"; then abort_reason="Failed to create temporarily libssl download file."; abort; fi
    echo -e "$(date +%F-%T.%6N) | Downloading ${libssl_package} to ${libssl_temp}" &>> "${eus_dir}/logs/libssl.log"
    if curl "${nos_curl_argument[@]}" --fail --output "$libssl_temp" "${libssl_package}" &>> "${eus_dir}/logs/libssl.log"; then
      if command -v dpkg-deb &> /dev/null; then
        if ! dpkg-deb --info "${libssl_temp}" &> /dev/null; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${libssl_package} was not a debian file format..." &>> "${eus_dir}/logs/libssl.log"; rm --force "$libssl_temp" &> /dev/null; continue; fi
        # xenial builds depend on multiarch-support, which no longer exists on newer releases; installing it would leave libssl permanently broken.
        if dpkg-deb --field "${libssl_temp}" Depends 2> /dev/null | grep -q "multiarch-support" && ! dpkg-query --show --showformat='${Status}' multiarch-support 2> /dev/null | grep -q "ok installed" && ! apt-cache policy multiarch-support 2> /dev/null | grep -Eq "Candidate: [^(]"; then
          echo -e "$(date +%F-%T.%6N) | ${libssl_package} depends on multiarch-support, which can't be satisfied on this system, skipping..." &>> "${eus_dir}/logs/libssl.log"; rm --force "$libssl_temp" &> /dev/null; continue
        fi
      fi
      if [[ "${libssl_download_success_message}" != 'true' ]]; then echo -e "${GREEN}#${RESET} Successfully downloaded libssl! \\n"; libssl_download_success_message="true"; fi
      check_dpkg_lock
      if [[ "${libssl_installing_message}" != 'true' ]]; then echo -e "${GRAY_R}#${RESET} Installing libssl..."; libssl_installing_message="true"; fi
      # dpkg first: apt refuses to install a local .deb while other packages (e.g. mongodb-org-server waiting for libssl1.0.0) already have unmet dependencies.
      if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --force-confdef --force-confold -i "$libssl_temp" &>> "${eus_dir}/logs/libssl.log"; then
        echo -e "${GREEN}#${RESET} Successfully installed libssl! \\n"
        libssl_install_success="true"
        break
      elif { check_dpkg_lock; "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "$libssl_temp" &>> "${eus_dir}/logs/libssl.log"; }; then
        echo -e "${GREEN}#${RESET} Successfully installed libssl! \\n"
        libssl_install_success="true"
        break
      else
        check_unmet_dependencies
        broken_packages_check
        attempt_recover_broken_packages
        add_apt_option_no_install_recommends="true"; get_apt_options
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "$libssl_temp" &>> "${eus_dir}/logs/libssl.log"; then
          echo -e "${GREEN}#${RESET} Successfully installed libssl! \\n"
          libssl_install_success="true"
          break
        else
          check_dpkg_lock
          if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i "$libssl_temp" &>> "${eus_dir}/logs/libssl.log"; then
            echo -e "${GREEN}#${RESET} Successfully installed libssl! \\n"
            libssl_install_success="true"
            break
          else
            if [[ "${libssl_install_failed_message}" != 'true' ]]; then echo -e "${RED}#${RESET} Failed to install libssl... trying some different versions... \\n"; echo -e "${GRAY_R}#${RESET} Attempting to install different versions..."; libssl_install_failed_message="true"; fi
            rm --force "$libssl_temp" &> /dev/null
          fi
        fi
        get_apt_options
      fi
    else
      echo -e "$(date +%F-%T.%6N) | Failed to download ${libssl_package}..." &>> "${eus_dir}/logs/libssl.log"
      rm --force "$libssl_temp" &> /dev/null
      libssl_download_failed="true"
    fi
  done < <(libssl_package_urls)
  if [[ "${libssl_package_empty}" != 'false' ]]; then
    if [[ -n "${libssl_package_name}" ]]; then
      libssl_set_archive_bases
      curl "${curl_argument[@]}" --head "${libssl_archive_base}/dists/${libssl_index_suites%% *}/main/binary-${architecture}/Packages.xz" &> /tmp/EUS/libssl.html
    else
      curl "${curl_argument[@]}" "${libssl_repo_url}/pool/main/o/${libssl_url_arg}/?C=M;O=D" &> /tmp/EUS/libssl.html
    fi
    if ! [[ -s "${eus_dir}/logs/libssl-failure-debug-info.json" ]] || ! jq empty "${eus_dir}/logs/libssl-failure-debug-info.json"; then
      libssl_json_time="$(date +%F-%T.%6N)"
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq -n \
          --argjson "libssl failures" "$( 
            jq -n \
              --argjson "${libssl_json_time}" "{ \"version\" : \"$libssl_version\", \"URL Argument\" : \"$libssl_url_arg\", \"Grep Argument\" : \"$libssl_grep_arg\", \"Repository URL\" : \"$libssl_repo_url\", \"Curl Results\" : \"\" }" \
               '$ARGS.named'
          )" \
          '$ARGS.named' &> "${eus_dir}/logs/libssl-failure-debug-info.json"
      else
        jq -n \
          --arg libssl_version "${libssl_version}" \
          --arg libssl_url_arg "${libssl_url_arg}" \
          --arg libssl_grep_arg "${libssl_grep_arg}" \
          --arg libssl_repo_url "${libssl_repo_url}" \
          '{ 
            "libssl failures": {
              "version": $libssl_version,
              "URL Argument": $libssl_url_arg,
              "Grep Argument": $libssl_grep_arg,
              "Repository URL": $libssl_repo_url,
              "Curl Results": ""
            }
          }' &> "${eus_dir}/logs/libssl-failure-debug-info.json"
      fi
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --arg libssl_json_time "${libssl_json_time}" --arg libssl_curl_results "$(</tmp/EUS/libssl.html)" '."libssl failures"."'"${libssl_json_time}"'"."Curl Results"=$libssl_curl_results' "${eus_dir}/logs/libssl-failure-debug-info.json" > "${eus_dir}/logs/libssl-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg libssl_json_time "$libssl_json_time" --arg libssl_curl_results "$(</tmp/EUS/libssl.html)" '.["libssl failures"][$libssl_json_time]["Curl Results"] = $libssl_curl_results' "${eus_dir}/logs/libssl-failure-debug-info.json" > "${eus_dir}/logs/libssl-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move_file="${eus_dir}/logs/libssl-failure-debug-info.json"; eus_database_move_log_file="${eus_dir}/logs/libssl-failure-debug-info.log"; eus_database_move
    else
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --arg libssl_repo_url "${libssl_repo_url}" --arg libssl_grep_arg "${libssl_grep_arg}" --arg libssl_url_arg "${libssl_url_arg}" --arg libssl_version "${libssl_version}" --arg version "${version}" --arg libssl_curl_results "$(</tmp/EUS/libssl.html)" '."libssl failures" += {"'"$(date +%F-%T.%6N)"'": {"version": $libssl_version, "URL Argument": $libssl_url_arg, "Grep Argument": $libssl_grep_arg, "Repository URL": $libssl_repo_url, "Curl Results": $libssl_curl_results}}' "${eus_dir}/logs/libssl-failure-debug-info.json" > "${eus_dir}/logs/libssl-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg libssl_repo_url "$libssl_repo_url" --arg libssl_grep_arg "$libssl_grep_arg" --arg libssl_url_arg "$libssl_url_arg" --arg libssl_version "$libssl_version" --arg version "$version" --arg libssl_curl_results "$(</tmp/EUS/libssl.html)" --arg current_time "$current_time" '.["libssl failures"][$current_time] = {"version": $libssl_version, "URL Argument": $libssl_url_arg, "Grep Argument": $libssl_grep_arg, "Repository URL": $libssl_repo_url, "Curl Results": $libssl_curl_results}' "${eus_dir}/logs/libssl-failure-debug-info.json" > "${eus_dir}/logs/libssl-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move_file="${eus_dir}/logs/libssl-failure-debug-info.json"; eus_database_move_log_file="${eus_dir}/logs/libssl-failure-debug-info.log"; eus_database_move
    fi
    rm --force /tmp/EUS/libssl.html &> /dev/null
    abort_reason="Failed to locate any libssl packages for version ${libssl_version}."
    abort
  fi
  if [[ "${libssl_install_success}" != 'true' && "${libssl_download_failed}" == 'true' && "${libssl_install_failed_message}" != 'true' ]]; then abort_reason="Failed to download libssl."; abort; fi
  if [[ "${libssl_install_success}" != 'true' ]]; then apt-cache policy libc6 libssl3 &>> "${eus_dir}/logs/libssl.log"; abort_reason="Failed to install libssl."; abort; fi
  rm --force "$libssl_temp" 2> /dev/null
}

libssl_installation_check() {
  local libssl_dep_regex='libssl1\.0\.0$|libssl1\.1$|libssl3(t64)?$'
  local libssl_installed_server_pkg libssl_installed_depends
  if [[ -n "${mongodb_package_libssl}" ]]; then
    if apt-cache policy "^${mongodb_package_libssl}$" | grep -ioq "candidate"; then
      if [[ -n "${mongodb_package_version_libssl}" ]]; then
        required_libssl_version="$(apt-cache depends "${mongodb_package_libssl}=${mongodb_package_version_libssl}" 2> /dev/null | sed -e 's/>//g' -e 's/<//g' | grep -Eio "${libssl_dep_regex}" | head -n1)"
      else
        required_libssl_version="$(apt-cache depends "${mongodb_package_libssl}" 2> /dev/null | sed -e 's/>//g' -e 's/<//g' | grep -Eio "${libssl_dep_regex}" | head -n1)"
      fi
      required_libssl_version="${required_libssl_version%t64}"
      if ! [[ "${required_libssl_version}" =~ (libssl1.0.0|libssl1.1|libssl3) ]]; then echo -e "$(date +%F-%T.%6N) | mongodb_package_libssl was \"${mongodb_package_libssl}\", mongodb_package_version_libssl was \"${mongodb_package_version_libssl}\", required_libssl_version was \"${required_libssl_version}\"..." &>> "${eus_dir}/logs/libssl-dynamic-failure.log"; unset required_libssl_version; fi
      unset mongodb_package_libssl
      unset mongodb_package_version_libssl
    fi
  fi
  if [[ -z "${required_libssl_version}" ]]; then
    if [[ "${mongodb_package_requirement_check}" == 'true' ]]; then
      for libssl_installed_server_pkg in "${gr_mongod_name}" "mongodb-org-server"; do
        if "$(which dpkg)" -l "${libssl_installed_server_pkg}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
          libssl_installed_depends="$(dpkg-query -W -f='${Depends}\n' "${libssl_installed_server_pkg}" 2> /dev/null | tr ',|' '\n' | grep -Eio 'libssl1\.0\.0|libssl1\.1|libssl3(t64)?' | head -n1)"
          required_libssl_version="${libssl_installed_depends%t64}"
          if [[ -n "${required_libssl_version}" ]]; then break; fi
        fi
      done
      unset mongodb_package_requirement_check
    fi
  fi
  if [[ -z "${required_libssl_version}" ]]; then
    if [[ "${mongo_version_max}" == '80' ]]; then
      required_libssl_version="libssl3"
    elif [[ "${mongo_version_max}" =~ ^(60|70)$ ]]; then
      if grep -sioq "jammy\\|noble\\|bookworm\\|trixie" /etc/apt/sources.list.d/mongodb-org-*.list /etc/apt/sources.list.d/mongodb-org-*.sources 2> /dev/null \
         || "$(which dpkg)" -l libssl3 libssl3t64 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
        required_libssl_version="libssl3"
      else
        required_libssl_version="libssl1.1"
      fi
    elif [[ "${mongo_version_max}" =~ ^[0-9]+$ && "${mongo_version_max}" -ge '36' ]]; then
      required_libssl_version="libssl1.1"
    elif [[ "${mongo_version_max}" =~ ^[0-9]+$ && "${mongo_version_max}" -lt '36' ]]; then
      required_libssl_version="libssl1.0.0"
    fi
  fi
  unset libssl_install_required libssl_package_name libssl_index_suites libssl_download_failed libssl_install_failed_message
  if [[ "${required_libssl_version}" == 'libssl3' ]]; then
    libssl_version="3.0.0"
    libssl_url_arg="openssl"
    libssl_grep_arg="libssl3_3.0.*${architecture}.deb"
    if ! [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      libssl_package_name="libssl3"
      libssl_index_suites="jammy-updates jammy-security jammy"
    fi
    if ! "$(which dpkg)" -l libssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      libssl_install_required="true"
      if "$(which dpkg)" -l libssl3t64 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then unset libssl_install_required; fi
    elif [[ "$(dpkg-query --showformat='${Version}' --show libssl3 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -lt "${libssl_version//./}" ]]; then
      libssl_install_required="true"
    fi
    if [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      libssl_repo_url="${http_or_https}://deb.debian.org/debian"
    else
      if [[ "${architecture}" =~ (amd64|i386) ]]; then
        libssl_repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
      else
        libssl_repo_url="${http_or_https}://ports.ubuntu.com"
      fi
    fi
    # Prefer the distribution's native libssl3t64 package when it provides libssl3.
    # This avoids installing an older standalone libssl3 .deb over files owned by packages such as openssl-provider-legacy on newer Ubuntu releases.
    if [[ "${libssl_install_required}" == 'true' ]]; then
      libssl3t64_candidate="$(apt-cache policy libssl3t64 2>/dev/null | awk '/Candidate:/ {print $2; exit}')"
      if [[ -n "${libssl3t64_candidate}" && "${libssl3t64_candidate}" != '(none)' ]] && \
         apt-cache show "libssl3t64=${libssl3t64_candidate}" 2>/dev/null | grep -Eiq '^Provides:.*(^|[[:space:],])libssl3([[:space:]=(,]|$)'; then
        if dpkg --compare-versions "${libssl3t64_candidate}" ge "3.0.0"; then
          echo -e "$(date +%F-%T.%6N) | Native libssl3t64 candidate ${libssl3t64_candidate} provides libssl3; attempting installation through APT..." &>> "${eus_dir}/logs/libssl.log"
          check_dpkg_lock
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install libssl3t64 &>> "${eus_dir}/logs/libssl.log"; then
            echo -e "${GREEN}#${RESET} Successfully installed the native libssl3t64 package! \\n"
            unset libssl_install_required
          else
            apt-cache policy libssl3t64 libssl3 &>> "${eus_dir}/logs/libssl.log"
            abort_reason="Failed to install the native libssl3t64 package required to satisfy libssl3."
            abort
          fi
        fi
      fi
    fi
    if [[ "${libssl_install_required}" == 'true' ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f1)" -lt "2" ]] || [[ "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f1)" == "2" && "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f2)" -lt "34" ]]; then
        if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish) ]]; then
          if [[ "${architecture}" =~ (amd64|i386) ]]; then
            repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
            repo_codename_argument="-security"
            repo_component="main"
          else
            repo_url="${http_or_https}://ports.ubuntu.com"
            repo_codename_argument="-security"
            repo_component="main universe"
          fi
          repo_codename="jammy"
        elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye) ]]; then
          repo_codename="bookworm"
          get_repo_url
          repo_component="main"
        fi
        add_repositories
        run_apt_get_update_with_sha1_fallback
      fi
    fi
  elif [[ "${required_libssl_version}" == 'libssl1.1' ]]; then
    libssl_version="1.1.0"
    libssl_url_arg="openssl"
    libssl_grep_arg="libssl1.1.*${architecture}.deb"
    # Ubuntu's security.ubuntu.com now answers directory listings with 403, so resolve the .deb via the Packages index instead (Debian's deb.debian.org still lists directories).
    if ! [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      libssl_package_name="libssl1.1"
      libssl_index_suites="focal-updates focal-security focal"
    fi
    if ! "$(which dpkg)" -l libssl1.1 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      libssl_install_required="true"
    elif [[ "$(dpkg-query --showformat='${Version}' --show libssl1.1 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g')" -lt "${libssl_version//./}" ]]; then
      libssl_install_required="true"
    fi
    if [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
      libssl_repo_url="${http_or_https}://deb.debian.org/debian"
    else
      if [[ "${architecture}" =~ (amd64|i386) ]]; then
        libssl_repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
      else
        libssl_repo_url="${http_or_https}://ports.ubuntu.com"
      fi
    fi
    if [[ "${libssl_install_required}" == 'true' ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f1)" -lt "2" ]] || [[ "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f1)" == "2" && "$(dpkg-query --showformat='${version}' --show libc6 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | cut -d'.' -f2)" -lt "29" ]]; then
        if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan) ]]; then
          if [[ "${architecture}" =~ (amd64|i386) ]]; then
            get_repo_url_security_url="true"
            get_repo_url
            repo_codename_argument="-security"
            repo_component="main"
          else
            repo_url="${http_or_https}://ports.ubuntu.com"
            repo_component="main universe"
          fi
          repo_codename="focal"
          get_repo_url
        elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster) ]]; then
          repo_codename="bullseye"
          get_repo_url
          repo_component="main"
        fi
        add_repositories
        run_apt_get_update_with_sha1_fallback
      fi
    fi
  elif [[ "${required_libssl_version}" == 'libssl1.0.0' ]]; then
    libssl_version="1.0.2"
    libssl_url_arg="openssl1.0"
    libssl_grep_arg="libssl1.0.*${architecture}.deb"
    libssl_package_name="libssl1.0.0"
    libssl_index_suites="bionic-updates bionic-security bionic xenial-updates xenial-security xenial"
    if ! "$(which dpkg)" -l libssl1.0.0 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      libssl_install_required="true"
    elif [[ "$(dpkg-query --showformat='${Version}' --show libssl1.0.0 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g')" -lt "${libssl_version//./}" ]]; then
      libssl_install_required="true"
    fi
    if [[ "${architecture}" =~ (amd64|i386) ]]; then
      libssl_repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
    else
      libssl_repo_url="${http_or_https}://ports.ubuntu.com"
    fi
  else
    echo -e "$(date +%F-%T.%6N) | ${mongodb_package_libssl} doesn't appear to required libssl..." &>> "${eus_dir}/logs/libssl-dynamic-failure.log"
  fi
  if [[ "${libssl_install_required}" == 'true' ]]; then libssl_installation; fi
  unset required_libssl_version libssl_package_name libssl_index_suites
}

###################################################################################################################################################################################################

required_mongo_packages_missing() {
  echo -e "\\n${RED}----${RESET}\\n"
  echo -e "${GRAY_R}#${RESET} Required MongoDB packages failed to install... multiple script options will fail to run..."
  while true; do
    if [[ "${script_option_skip}" != 'true' ]]; then read -rp $'\033[39m#\033[0m Do you want to continue the script? (y/N) ' yes_no; fi
    case "$yes_no" in
        [Yy]*) break;;
        [Nn]*|"") abort_reason="Required MongoDB Packages failed to install, does not want to continue with script."; abort_function_skip_reason="true"; abort; break;;
        *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
    esac
  done
}

mongo_last_attempt() {
  unset mongo_last_attempt_install_success
  unset mongo_last_attempt_install_failed_message
  unset mongo_last_attempt_download_success_message
  echo -e "${RED}#${RESET} Trying to install ${mongo_last_attempt_name}..."
  if [[ "${manually_setmongo_last_attempt_version}" != 'true' ]]; then
    if [[ "${ignore_mongo_last_attempt_version}" == 'true' ]]; then
      mongo_last_attempt_version=""
    else
      mongo_last_attempt_version="$("$(which dpkg)" -l | grep "mongodb-server" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1 | cut -d'.' -f1,2)"
    fi
  fi
  if [[ "${mongo_last_attempt_type}" == 'tools' ]]; then
    repo_archive_array=( "${http_or_https}://archive.ubuntu.com/ubuntu/pool/universe/m/mongo-tools/" "${http_or_https}://ports.ubuntu.com/pool/universe/m/mongo-tools/" "${http_or_https}://old-releases.ubuntu.com/ubuntu/pool/universe/m/mongo-tools/" "${http_or_https}://archive.debian.org/debian/pool/main/m/mongo-tools/" )
    mongo_last_attempt_name="mongo-tools"
  elif [[ "${mongo_last_attempt_type}" == 'clients' ]]; then
    repo_archive_array=( "${http_or_https}://archive.ubuntu.com/ubuntu/pool/universe/m/mongodb/" "${http_or_https}://ports.ubuntu.com/pool/universe/m/mongodb/" "${http_or_https}://old-releases.ubuntu.com/ubuntu/pool/universe/m/mongodb/" "${http_or_https}://archive.debian.org/debian/pool/main/m/mongodb/" )
    mongo_last_attempt_name="mongodb-clients"
  elif [[ "${mongo_last_attempt_type}" == 'server' ]]; then
    repo_archive_array=( "${http_or_https}://archive.ubuntu.com/ubuntu/pool/universe/m/mongodb/" "${http_or_https}://ports.ubuntu.com/pool/universe/m/mongodb/" "${http_or_https}://old-releases.ubuntu.com/ubuntu/pool/universe/m/mongodb/" "${http_or_https}://archive.debian.org/debian/pool/main/m/mongodb/" )
    mongo_last_attempt_name="mongodb-server"
  fi
  for repo_archive in "${repo_archive_array[@]}"; do
    while read -r mongo_last_attempt_package; do
      mongo_last_attempt_package_empty="false"
      echo -e "\\n${GRAY_R}#${RESET} Downloading ${mongo_last_attempt_name}..."
      if ! mongo_last_attempt_temp="$(mktemp --tmpdir=/tmp mongo_last_attempt_XXXXX.deb)"; then abort_reason="Failed to create temporarily MongoDB download file."; abort; fi
      echo -e "$(date +%F-%T.%6N) | Downloading ${repo_archive}${mongo_last_attempt_package} to ${mongo_last_attempt_temp}" &>> "${eus_dir}/logs/unifi-database-required.log"
      if curl "${nos_curl_argument[@]}" --output "$mongo_last_attempt_temp" "${repo_archive}${mongo_last_attempt_package}" &>> "${eus_dir}/logs/unifi-database-required.log"; then
        if command -v dpkg-deb &> /dev/null; then if ! dpkg-deb --info "${mongo_last_attempt_temp}" &> /dev/null; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${repo_archive}${mongo_last_attempt_package} was not a debian file format..." &>> "${eus_dir}/logs/unifi-database-required.log"; continue; fi; fi
        if [[ "${mongo_last_attempt_download_success_message}" != 'true' ]]; then echo -e "${GREEN}#${RESET} Successfully downloaded ${mongo_last_attempt_name}! \\n"; mongo_last_attempt_download_success_message="true"; fi
        echo -e "${GRAY_R}#${RESET} Installing ${mongo_last_attempt_name}..."
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "$mongo_last_attempt_temp" &>> "${eus_dir}/logs/unifi-database-required.log"; then
          echo -e "${GREEN}#${RESET} Successfully installed ${mongo_last_attempt_name}! \\n"
          mongo_last_attempt_install_success="true"
          break
        else
          if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i "$mongo_last_attempt_temp" &>> "${eus_dir}/logs/unifi-database-required.log"; then
            echo -e "${GREEN}#${RESET} Successfully installed ${mongo_last_attempt_name}! \\n"
            mongo_last_attempt_install_success="true"
            break
          fi
          if [[ "${mongo_last_attempt_install_failed_message}" != 'true' ]]; then
            echo -e "${RED}#${RESET} Failed to install ${mongo_last_attempt_name}... trying some different versions... \\n"
            echo -e "${GRAY_R}#${RESET} Attempting to install different versions... \\n"
            mongo_last_attempt_install_failed_message="true"
          fi
          rm --force "$mongo_last_attempt_temp" &> /dev/null
        fi
      else
        abort_reason="Failed to download ${mongo_last_attempt_name}."
        abort
      fi
    done < <(curl "${curl_argument[@]}" "${repo_archive}" | grep -io "${mongo_last_attempt_name}.*${mongo_last_attempt_version}.*${architecture}.deb"  | cut -d'"' -f1)
    if [[ "${mongo_last_attempt_package_empty}" != 'false' ]]; then
      echo -e "${RED}#${RESET} Failed to locate any MongoDB packages for version ${mongo_last_attempt_version}...\\n"
      curl "${curl_argument[@]}" "${repo_archive}" &> /tmp/EUS/mongodb.html
      if ! [[ -s "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json" ]] || ! jq empty "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json"; then
        mongodb_json_time="$(date +%F-%T.%6N)"
        if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
          jq -n \
            --argjson "MongoDB Last Attempt Failures" "$( 
              jq -n \
                --argjson "${mongodb_json_time}" "{ \"version\" : \"$mongo_last_attempt_version\", \"Repository URL\" : \"$repo_archive\", \"Architecture\" : \"$architecture\", \"Package\" : \"$mongo_last_attempt_package\", \"Curl Results\" : \"\" }" \
                 '$ARGS.named'
            )" \
            '$ARGS.named' &> "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json"
        else
          jq -n \
            --arg mongo_last_attempt_version "${mongo_last_attempt_version}" \
            --arg repo_archive "${repo_archive}" \
            --arg architecture "${architecture}" \
            --arg mongo_last_attempt_package "${mongo_last_attempt_package}" \
            '{
              "MongoDB Last Attempt Failures": {
                "version": $mongo_last_attempt_version,
                "Repository URL": $repo_archive,
                "Architecture": $architecture,
                "Package": $mongo_last_attempt_package,
                "Curl Results": ""
              }
            }' &> "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json"
        fi
        if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
          jq --arg mongodb_json_time "${mongodb_json_time}" --arg mongodb_curl_results "$(</tmp/EUS/mongodb.html)" '."MongoDB Last Attempt Failures"."'"${mongodb_json_time}"'"."Curl Results"=$mongodb_curl_results' "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json" > "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
        else
          jq --arg mongodb_json_time "$mongodb_json_time" --arg mongodb_curl_results "$(</tmp/EUS/mongodb.html)" '.["MongoDB Last Attempt Failures"][$mongodb_json_time]["Curl Results"] = $mongodb_curl_results' "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json" > "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
        fi
        eus_database_move_file="${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json"; eus_database_move_log_file="${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.log"; eus_database_move
      else
        if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
          jq --arg mongo_last_attempt_version "${mongo_last_attempt_version}" --arg repo_archive "${repo_archive}" --arg architecture "${architecture}" --arg mongo_last_attempt_package "${mongo_last_attempt_package}" --arg mongodb_curl_results "$(</tmp/EUS/mongodb.html)" '."MongoDB Last Attempt Failures" += {"'"$(date +%F-%T.%6N)"'": {"version": $mongo_last_attempt_version, "Repository URL": $repo_archive, "Architecture": $architecture, "Package": $mongo_last_attempt_package, "Curl Results": $mongodb_curl_results}}' "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json" > "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
        else
          jq --arg mongo_last_attempt_version "$mongo_last_attempt_version" --arg repo_archive "$repo_archive" --arg architecture "$architecture" --arg mongo_last_attempt_package "$mongo_last_attempt_package" --arg mongodb_curl_results "$(</tmp/EUS/mongodb.html)" --arg libssl_curl_results "$(</tmp/EUS/libssl.html)" --arg current_time "$current_time" '.["MongoDB Last Attempt Failures"][$current_time] = {"version": $mongo_last_attempt_version, "Repository URL": $repo_archive, "Architecture": $architecture, "Package": $mongo_last_attempt_package, "Curl Results": $mongodb_curl_results}' "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json" > "${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
        fi
        eus_database_move_file="${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.json"; eus_database_move_log_file="${eus_dir}/logs/mongodb-last-attempt-failure-debug-info.log"; eus_database_move
      fi
    fi
    if [[ "${mongo_last_attempt_install_success}" == 'true' ]]; then break; fi
	rm --force "$mongo_last_attempt_temp" 2> /dev/null
    rm --force /tmp/EUS/mongodb.html &> /dev/null
  done
  if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then
    echo -e "${RED}#${RESET} Failed to install ${mongo_last_attempt_name}...\\n"
    if [[ "${ignore_mongo_last_attempt_version}" != 'true' ]]; then
      ignore_mongo_last_attempt_version="true"
      echo -e "${RED}#${RESET} Attempting one last try without a version requirement... \\n"
      mongo_last_attempt
      unset ignore_mongo_last_attempt_version
    fi
  fi
}

if "$(which dpkg)" -l "${gr_mongod_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then mongodb_org_server_package="${gr_mongod_name}"; else mongodb_org_server_package="mongodb-org-server"; fi

if "$(which dpkg)" -l "${mongodb_org_server_package}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  mongodb_org_version="$(dpkg-query --showformat='${Version}' --show "${mongodb_org_server_package}" 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
  mongodb_org_version_major_minor="${mongodb_org_version%.*}"
  if ! "$(which dpkg)" -l mongodb-org-shell 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
	install_mongodb_org_shell="true"
  else
	install_mongodb_org_shell_version="$(dpkg-query --showformat='${version}' --show mongodb-org-shell 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
    install_mongodb_org_shell_major_minor="${install_mongodb_org_shell_version%.*}"
    if [[ "${install_mongodb_org_shell_major_minor}" != "${mongodb_org_version_major_minor}" ]]; then install_mongodb_org_shell="true"; fi
  fi
  if [[ "${install_mongodb_org_shell}" == 'true' ]]; then
    unset install_mongodb_org_shell
    echo -e "${GRAY_R}----${RESET}\\n"
    multiple_attempt_to_install_package_log="unifi-easy-update-script-required"
    multiple_attempt_to_install_package_task="install"
    multiple_attempt_to_install_package_attempts_max="3"
    multiple_attempt_to_install_package_name="mongodb-org-shell"
    multiple_attempt_to_install_package_version_with_equal_sign="=${mongodb_org_version}"
    multiple_attempt_to_install_package
    get_apt_options
  fi
fi
if "$(which dpkg)" -l "${mongodb_org_server_package}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  mongodb_org_version="$(dpkg-query --showformat='${Version}' --show "${mongodb_org_server_package}" 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
  mongodb_org_version_no_dots="${mongodb_org_version//./}"
  if [[ "${mongodb_org_version_no_dots::1}" -ge "5" ]]; then
    if [[ -z "$(mongosh --version 2> /dev/null)" ]]; then
      while read -r mongosh_package; do
        echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/mongosh-corruption.log"
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} ${mongosh_package} appears to be corrupted, purging the package..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "${mongosh_package}" &>> "${eus_dir}/logs/mongosh-corruption.log"; then
          echo -e "${GREEN}#${RESET} Successfully purged ${mongosh_package}! \\n"
        else
          echo -e "${RED}#${RESET} Failed to purge ${mongosh_package}...\\n"
          echo -e "${GRAY_R}#${RESET} Trying another method to get rid of ${mongosh_package}..."
          check_dpkg_lock
          if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "${mongosh_package}" &>> "${eus_dir}/logs/mongosh-corruption.log"; then
            echo -e "${GREEN}#${RESET} Successfully removed ${mongosh_package}! \\n"
          else
            echo -e "${RED}#${RESET} Failed to force remove ${mongosh_package}...\\n"
            abort_reason="Failed to purge ${mongosh_package}."; abort
          fi
        fi
      done < <("$(which dpkg)" -l | awk '$1 ~ /^(ii|hi)$/ {print $2}' | grep -E "^mongodb-mongosh-shared-openssl3$|^mongodb-mongosh-shared-openssl11$|^mongodb-mongosh$|^mongosh$")
    fi
    if ! apt-cache depends "${mongodb_org_server_package}" &> /dev/null; then silent_run_apt_get_update="true"; run_apt_get_update_with_sha1_fallback; fi
    mongodb_mongosh_libssl_version="$(apt-cache depends "${mongodb_org_server_package}"="${mongodb_org_version}" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
    if [[ -z "${mongodb_mongosh_libssl_version}" ]]; then
      mongodb_mongosh_libssl_version="$(apt-cache depends "${mongodb_org_server_package}" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
    fi
    if [[ "${mongodb_mongosh_libssl_version}" == 'libssl3' ]]; then
      mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl3"
    elif [[ "${mongodb_mongosh_libssl_version}" == 'libssl1.1' ]]; then
      mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl11"
    elif "$(which dpkg)" -l libssl3t64 libssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl3"
    else
      mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl11"
    fi
    if ! "$(which dpkg)" -l mongodb-mongosh-shared-openssl11 mongodb-mongosh-shared-openssl3 mongodb-mongosh mongosh 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      echo -e "${GRAY_R}----${RESET}\\n"
      mongodb_package_libssl="${mongodb_mongosh_install_package_name}"
      libssl_installation_check
      multiple_attempt_to_install_package_log="unifi-easy-update-script-required"
      multiple_attempt_to_install_package_task="install"
      multiple_attempt_to_install_package_attempts_max="3"
      multiple_attempt_to_install_package_name="${mongodb_mongosh_install_package_name}"
      multiple_attempt_to_install_package
      get_apt_options
    fi
  fi
fi
if "$(which dpkg)" -l mongodb-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  if ! "$(which dpkg)" -l mongodb-clients 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    check_dpkg_lock
    echo -e "${GRAY_R}----${RESET}\\n"
    echo -e "${GRAY_R}#${RESET} Installing required package mongodb-clients..."
    if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongodb-clients &>> "${eus_dir}/logs/unifi-easy-update-script-required.log"; then
      echo -e "${RED}#${RESET} Failed to install mongodb-clients...\\n"
      if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|sarah|serena|sonya|sylvia|tara|tessa|tina|tricia) ]]; then
        repo_component="main universe"
        repo_codename="xenial"
        get_repo_url
        add_repositories
        run_apt_get_update_with_sha1_fallback
      elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
        repo_component="main"
        repo_codename="stretch"
        get_repo_url
        add_repositories
        run_apt_get_update_with_sha1_fallback
      fi
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Trying to install mongodb-clients for the second time..."
      if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongodb-clients &>> "${eus_dir}/logs/unifi-easy-update-script-required.log"; then
        echo -e "${RED}#${RESET} Failed to install mongodb-clients for the second time...\\n"
        echo -e "${GRAY_R}#${RESET} Trying to install mongodb-clients for the thurd time..."
        mongo_last_attempt_type="clients"
        mongo_last_attempt
        if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then required_mongo_packages_missing; fi
	  else
        echo -e "${GREEN}#${RESET} Successfully installed mongodb-clients! \\n" && sleep 2
      fi
	else
      echo -e "${GREEN}#${RESET} Successfully installed mongodb-clients! \\n" && sleep 2
    fi
  fi
fi

compress_and_relocate_database_recovery_logs() {
  local recovery_epoch
  recovery_epoch="$(date +%s)"
  local log_files
  log_files="$(grep -raEl "This version of MongoDB is too recent to start up on the existing data files|This may be due to an unsupported upgrade or downgrade.|UPGRADE PROBLEM|Cannot start server with an unknown storage engine|unsupported WiredTiger file version|DBException in initAndListen, terminating" "/usr/lib/unifi/logs")"
  if [[ -n "${log_files}" ]]; then
    echo -e "${GRAY_R}#${RESET} Compressing the previous MongoDB logs into an archive..."
    if command -v xz &> /dev/null; then
      echo "Starting to compress the mongodb logs into \"${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.xz\"" &>>"${eus_dir}/logs/database-recovery-log-compression.log"
      if tar -Jcvf "${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.xz" "${log_files}" &>>"${eus_dir}/logs/database-recovery-log-compression-debug.log"; then compress_success="true"; fi
    elif command -v bzip2 &> /dev/null; then
      echo "Starting to compress the mongodb logs into \"${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.bz2\"" &>> "${eus_dir}/logs/database-recovery-log-compression.log"
      if tar -jcvf "${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.bz2" "${log_files}" &>> "${eus_dir}/logs/database-recovery-log-compression-debug.log"; then compress_success="true"; fi
    elif command -v gzip &> /dev/null; then
      echo "Starting to compress the mongodb logs into \"${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.gz\"" &>> "${eus_dir}/logs/database-recovery-log-compression.log"
      if tar -zcvf "${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.tar.gz" "${log_files}" &>> "${eus_dir}/logs/database-recovery-log-compression-debug.log"; then compress_success="true"; fi
    elif command -v zip &> /dev/null; then
      echo "Starting to compress the mongodb logs into \"${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.zip\"" &>> "${eus_dir}/logs/database-recovery-log-compression.log"
      if zip "${eus_dir}/logs/unifi-database-recovery-${recovery_epoch}.zip" "${log_files}" &>> "${eus_dir}/logs/database-recovery-log-compression-debug.log"; then compress_success="true"; fi
    else
      echo -e "${YELLOW}#${RESET} Failed to locate any compression tool... \\n"
    fi
    if [[ "${compress_success}" == 'true' ]]; then
      if command -v truncate &> /dev/null; then
        truncate -s 0 "${log_files}" &>> "${eus_dir}/logs/database-recovery-log-compression-debug.log"
      else
        echo -n | tee "${log_files}" &>> "${eus_dir}/logs/database-recovery-log-compression-debug.log"
      fi
      echo -e "${GREEN}#${RESET} Successfully compressed the previous MongoDB logs into an archive! \\n"
    fi
  fi
}

# Check if user performed an incorrect MongoDB upgrade.
if [[ -d "/usr/lib/unifi/logs/" ]]; then unifi_logs_location="$(readlink -f /usr/lib/unifi/logs)"; else unifi_logs_location="/var/log/unifi"; fi
if [[ -d "${unifi_logs_location}/" ]]; then
  if [[ "$(command -v zgrep)" ]]; then grep_command="zgrep"; else grep_command="grep"; fi
  get_unifi_api_ports
  get_unifi_application_status
  get_uos_server_variables
  get_uos_server_status
  if [[ "${application_up}" == 'true' ]]; then
    if [[ "$(du -b "${unifi_logs_location}/mongod.log" 2> /dev/null | awk '{print$1}')" -gt "5368709120 " ]]; then grep_matches="-m 2"; fi
  else
    if [[ "$(du -b "${unifi_logs_location}/mongod.log" 2> /dev/null | awk '{print$1}')" -gt "5368709120 " ]]; then grep_matches="-m 10"; fi
  fi
  while read -r found_mongodb_version; do
    found_mongodb_version_fd="$(echo "${found_mongodb_version}" | cut -d'.' -f1)"
    found_mongodb_version_sd="$(echo "${found_mongodb_version}" | cut -d'.' -f2)"
    found_mongodb_version_td="$(echo "${found_mongodb_version}" | cut -d'.' -f3)"
    while read -r file; do
      if ! "${grep_command}" ${grep_matches:+${grep_matches}} -A100 -aE "${found_mongodb_version_fd}\.${found_mongodb_version_sd}\.${found_mongodb_version_td}" "${file}" | sed -n "/${found_mongodb_version_fd}\.${found_mongodb_version_sd}\.${found_mongodb_version_td}/,/SERVER RESTARTED/p" | sed -e "1s/^.*${found_mongodb_version_fd}\.${found_mongodb_version_sd}\.${found_mongodb_version_td} //; /^SERVER RESTARTED/d" | grep -sqiaE "This version of MongoDB is too recent to start up on the existing data files|This may be due to an unsupported upgrade or downgrade.|UPGRADE PROBLEM|Cannot start server with an unknown storage engine|unsupported WiredTiger file version|DBException in initAndListen, terminating"; then
        last_known_good_mongodb_version="${found_mongodb_version}"
        echo -e "$(date +%F-%T.%6N) | Last known good MongoDB version is \"${last_known_good_mongodb_version}\" found in \"${file}\"!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
        continue
      else
        if [[ -n "${last_known_good_mongodb_version}" && "${last_known_good_mongodb_version}" == "${found_mongodb_version}" ]]; then unset last_known_good_mongodb_version; fi
        echo -e "$(date +%F-%T.%6N) | \"${found_mongodb_version}\" is marked as bad in \"${file}\"..." &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"; wait; break
      fi
    done < <(find "${unifi_logs_location}/" -maxdepth 1 -type f -print0 | while IFS= read -r -d '' file; do if "${grep_command}" ${grep_matches:+${grep_matches}} -Eial "db version v${found_mongodb_version}|buildInfo\":{\"version\":\"${found_mongodb_version}\"" "$file" > /dev/null 2>&1; then if [[ -e "$file" ]]; then stat --format '%Y %n' "$file"; fi; fi; done | sort -nr | awk '{print $2}')
    if [[ -n "${last_known_good_mongodb_version}" ]]; then wait; break; fi
  done < <(find "${unifi_logs_location}/" -maxdepth 1 -type f -print0 | xargs -0 "${grep_command}" ${grep_matches:+${grep_matches}} -sEioa "db version v[0-9].[0-9].[0-9]{1,2}|buildInfo\":{\"version\":\"[0-9].[0-9].[0-9]{1,2}\"" | sed -e 's/^.*://' -e 's/db version v//g' -e 's/buildInfo":{"version":"//g' -e 's/"//g' | sort -rV | uniq)
  if [[ -z "${last_known_good_mongodb_version}" ]]; then
    if [[ -e "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log" ]]; then
      mapfile -t eus_marked_bad_versions < <("${grep_command}" -E '"[0-9]+\.[0-9]+\.[0-9]+" .* bad' "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log" | sed -E 's/.*"([0-9]+\.[0-9]+\.[0-9]+)".*/\1/' | sort -rV | uniq)
      mapfile -t dpkg_log_mongodb_server_versions < <(find /var/log/ -maxdepth 1 -type f -name "dpkg*" -print0 | xargs -0 "${grep_command}" ${grep_matches:+${grep_matches}} -sEia "upgrade mongodb-org-server|upgrade mongodb-server|upgrade mongod-armv8|upgrade mongod-amd64" | awk '{for(i=1;i<NF;i++) if ($i == "upgrade") {print $(i+2); break}}' | cut -d':' -f2 | sed -E 's/-.*//' | sort -rV | uniq)
      for version in "${dpkg_log_mongodb_server_versions[@]}"; do
        if [[ ! " ${eus_marked_bad_versions[*]} " =~ ${version} ]]; then
          dpkg_log_mongodb_server="${version}"
          break
        fi
      done
    fi
  fi
  if [[ -n "${last_known_good_mongodb_version}" ]]; then
    echo -e "$(date +%F-%T.%6N) | Using last known good MongoDB version \"${last_known_good_mongodb_version}\" from the MongoDB logs!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
    previous_mongodb_version="${last_known_good_mongodb_version//./}"
    previous_mongodb_version_with_dot="${last_known_good_mongodb_version}"
  elif [[ -n "${dpkg_log_mongodb_server}" ]]; then
    echo -e "$(date +%F-%T.%6N) | Using last known good MongoDB version \"${dpkg_log_mongodb_server}\" from the dpkg logs!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
    previous_mongodb_version="${dpkg_log_mongodb_server//./}"
    previous_mongodb_version_with_dot="${dpkg_log_mongodb_server}"
  else
    if [[ -e "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log" ]]; then
      dynamic_bad_mongodb_versions=()
      while IFS= read -r line; do
        dynamic_bad_mongodb_versions+=("${line}")
      done < <(sed -n 's/.*"\([^"]*\)" is marked as bad.*/\1/p' "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log" | sort -r | uniq)
      while read -r eus_db_mongodb_version; do
        if [[ ! "${dynamic_bad_mongodb_versions[*]}" =~ ${eus_db_mongodb_version} ]]; then
          previous_mongodb_version="${eus_db_mongodb_version//./}"
          previous_mongodb_version_with_dot="${eus_db_mongodb_version}"
          echo -e "$(date +%F-%T.%6N) | Last known good MongoDB version is \"${eus_db_mongodb_version}\" found in the EUS database!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
          break
        fi
      done < <(jq -r '.scripts."UniFi Network Easy Update Script".tasks | to_entries[] | select(.key | startswith("mongodb-upgrade")) | .value[].from' "${eus_dir}/db/db.json" 2> /dev/null | sort -r | uniq)
    fi
  fi
fi

# downgrade arm64 to 4.4.18 if 4.4 MongoDB is installed.
if "$(which dpkg)" -l mongodb-org-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  installed_mongodb_org_version_check="$(dpkg-query --showformat='${version}' --show mongodb-org-server 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/\.//g')"
  if [[ "${installed_mongodb_org_version_check::2}" == '44' && "$(dpkg-query --showformat='${version}' --show mongodb-org-server 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' | awk -F. '{print $3}')" -ge "19" ]]; then if [[ "${glennr_mongod_compatible}" == "true" && "${avx_compatible}" != 'true' ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ "${installed_mongodb_org_version_check::2}" -gt '44' ]]; then if [[ "${glennr_mongod_compatible}" == "true" && "${official_mongodb_compatible}" != 'true' ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ -n "${previous_mongodb_version}" ]]; then if [[ "${installed_mongodb_org_version_check::2}" != "${previous_mongodb_version::2}" ]] && [[ "${previous_mongodb_version::2}" != "$((${installed_mongodb_org_version_check::2} - 2))" ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ -n "${dpkg_log_mongodb_server}" ]]; then if [[ "${installed_mongodb_org_version_check::2}" != "${previous_mongodb_version::2}" ]]; then unsupported_database_version_change="true"; fi; fi
elif "$(which dpkg)" -l mongodb-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  installed_mongodb_version_check="$(dpkg-query --showformat='${version}' --show mongodb-server 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/\.//g')"
  if [[ "${installed_mongodb_version_check::2}" == '44' && "$(dpkg-query --showformat='${version}' --show mongodb-server 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' | awk -F. '{print $3}')" -ge "19" ]]; then if [[ "${glennr_mongod_compatible}" == "true" ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ "${installed_mongodb_version_check::2}" -gt '44' ]]; then if [[ "${glennr_mongod_compatible}" == "true" && "${official_mongodb_compatible}" != 'true' ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ -n "${previous_mongodb_version}" ]]; then if [[ "${installed_mongodb_version_check::2}" != "${previous_mongodb_version::2}" ]] && [[ "${previous_mongodb_version::2}" != "$((${installed_mongodb_version_check::2} - 2))" ]]; then unsupported_database_version_change="true"; fi; fi
  if [[ -n "${dpkg_log_mongodb_server}" ]]; then if [[ "${installed_mongodb_version_check::2}" != "${previous_mongodb_version::2}" ]]; then unsupported_database_version_change="true"; fi; fi
fi

# Override MongoDB version change attempts when the application is up and running.
if [[ "${unsupported_database_version_change}" == 'true' ]]; then
  get_unifi_api_ports
  get_unifi_application_status
  get_uos_server_variables
  get_uos_server_status "localhost"
  if [[ "${application_up}" == 'true' ]]; then
    echo -e "$(date +%F-%T.%6N) | The Network Application appears to be functioning, cancelling any unsupported MongoDB version change fix attempts..." &>> "${eus_dir}/logs/mongodb-unsupported-version-change-override.log"
    echo -e "$(date +%F-%T.%6N) | previous_mongodb_version: ${previous_mongodb_version}, previous_mongodb_version_with_dot: ${previous_mongodb_version_with_dot}, unsupported_database_version_change: ${unsupported_database_version_change}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-override.log"
    unset previous_mongodb_version
    unset previous_mongodb_version_with_dot
    unset unsupported_database_version_change
  fi
fi

if [[ "${mongo_version_locked}" == '4.4.18' ]] || [[ "${unsupported_database_version_change}" == 'true' ]]; then
  if "$(which dpkg)" -l "${gr_mongod_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_org_version="$(dpkg-query --showformat='${version}' --show "${gr_mongod_name}" 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
    mongodb_org_version_no_dots="${mongodb_org_version//./}"
  elif "$(which dpkg)" -l mongodb-org-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_org_version="$(dpkg-query --showformat='${version}' --show mongodb-org-server 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
    mongodb_org_version_no_dots="${mongodb_org_version//./}"
  elif "$(which dpkg)" -l mongodb-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_org_version="$(dpkg-query --showformat='${version}' --show mongodb-server 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
    mongodb_org_version_no_dots="${mongodb_org_version//./}"
  fi
  if [[ "${mongodb_org_version_no_dots::2}" == '44' && "$(echo "${mongodb_org_version}" | cut -d'.' -f3)" -gt "18" ]] || [[ "${unsupported_database_version_change}" == 'true' ]]; then
    echo ""
    eus_directory_location="/tmp/EUS"
    eus_create_directories "mongodb"
    if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print$2}' | grep -iq "mongodb-org-server$" && [[ "${previous_mongodb_version::2}" =~ (50|60|70|80) ]]; then
      if [[ "${glennr_mongod_compatible}" == "true" ]]; then
        glennr_compiled_mongod="true"
      fi
    fi
    "$(which dpkg)" -l | grep "mongo-\\|mongodb-\\|mongod-" | grep "^ii\\|^hi\\|^hU\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print $2}' &> /tmp/EUS/mongodb/packages_list
    check_add_mongodb_repo_variable
    if [[ -n "${previous_mongodb_version}" ]]; then
      if [[ "${previous_mongodb_version::2}" == "26" ]]; then
        original_previous_mongodb_version="26"
        original_previous_mongodb_version_with_dot="3.0"
        previous_mongodb_version="30"
        previous_mongodb_version_with_dot="3.0"
      fi
      mongodb_add_repo_downgrade_variable="add_mongodb_${previous_mongodb_version::2}_repo"
      declare "$mongodb_add_repo_downgrade_variable=true"
      if [[ "${glennr_compiled_mongod}" == 'true' && "${previous_mongodb_version::2}" =~ (50|60|70|80) ]]; then
        mongod_add_repo_downgrade_variable="add_mongod_${previous_mongodb_version::2}_repo"
        declare "$mongod_add_repo_downgrade_variable=true"
      fi
      mongodb_downgrade_process="true"
    else
      add_mongodb_44_repo="true"
    fi
    if [[ -z "${mongo_version_locked}" ]]; then unset_mongo_version_locked="true"; fi
    if [[ -n "${mongodb_org_v}" ]]; then unset_mongodb_org_v="true"; unset mongodb_org_v; fi
    remove_older_mongodb_repositories
    skip_mongodb_org_v="true"
    add_mongodb_repo
    mongodb_package_libssl="mongodb-org-server"
    mongodb_package_version_libssl="${install_mongodb_version}"
    libssl_installation_check
    rm --force /tmp/EUS/mongodb/packages_remove_list &> /dev/null
    "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print$2}' | grep "^unifi$" | awk '{print $1}' &>> /tmp/EUS/mongodb/packages_remove_list
    cp /tmp/EUS/mongodb/packages_list /tmp/EUS/mongodb/packages_list.tmp &> /dev/null
    recovery_install_mongodb_version="${install_mongodb_version//./}"
    while read -r installed_mongodb_package; do
      if ! apt-cache policy "^${installed_mongodb_package}$" | grep -ioq "${install_mongodb_version}"; then
        if [[ "${installed_mongodb_package}" == "mongodb-server-core" ]] && [[ "${previous_mongodb_version::2}" != "24" ]]; then if sed -i "s/mongodb-server-core$/mongodb-org-server/g" /tmp/EUS/mongodb/packages_list; then echo "mongodb-server-core" &>> /tmp/EUS/mongodb/packages_remove_list; fi; fi
        if [[ "${installed_mongodb_package}" == "mongodb-server" ]] && [[ "${previous_mongodb_version::2}" != "24" ]]; then if sed -i "s/mongodb-server$/mongodb-org-server/g" /tmp/EUS/mongodb/packages_list; then echo "mongodb-server" &>> /tmp/EUS/mongodb/packages_remove_list; fi; fi
        if [[ "${installed_mongodb_package}" == "mongodb-clients" ]] && [[ "${previous_mongodb_version::2}" != "24" ]]; then if sed -i "s/mongodb-clients$/mongodb-org-shell/g" /tmp/EUS/mongodb/packages_list; then echo "mongodb-clients" &>> /tmp/EUS/mongodb/packages_remove_list; fi; fi
        if [[ "${installed_mongodb_package}" == "mongo-tools" ]] && [[ "${previous_mongodb_version::2}" != "24" ]]; then if sed -i "s/mongo-tools$/mongodb-org-tools/g" /tmp/EUS/mongodb/packages_list; then echo "mongo-tools" &>> /tmp/EUS/mongodb/packages_remove_list; fi; fi
        if [[ "${installed_mongodb_package}" == "mongodb-org-database-tools-extra" && "${recovery_install_mongodb_version::2}" -lt "44" ]]; then
          if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print$2}' | grep -iq "mongodb-org-database$"; then echo -e "mongodb-org-database" &>> /tmp/EUS/mongodb/packages_remove_list; fi
          if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print$2}' | grep -iq "mongodb-org-tools$"; then echo -e "mongodb-org-tools" &>> /tmp/EUS/mongodb/packages_remove_list; fi
          echo -e "mongodb-org-database-tools-extra" &>> /tmp/EUS/mongodb/packages_remove_list
        fi
        sed -i "/^${installed_mongodb_package}$/d" /tmp/EUS/mongodb/packages_list
      fi
      if [[ "${installed_mongodb_package}" == 'mongodb-org-server' && "${previous_mongodb_version::2}" =~ (50|60|70|80) && "${glennr_compiled_mongod}" == 'true' ]]; then
        if sed -i "s/mongodb-org-server$/${gr_mongod_name}/g" /tmp/EUS/mongodb/packages_list; then
          echo "mongodb-org-server" &>> /tmp/EUS/mongodb/packages_remove_list
          while read -r mongodb_org_server_dep; do
            if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "${mongodb_org_server_dep}$" && ! grep -ioq "${mongodb_org_server_dep}" /tmp/EUS/mongodb/packages_remove_list; then echo "${mongodb_org_server_dep}" &>> /tmp/EUS/mongodb/packages_remove_list; fi
          done < <(apt-cache rdepends "mongodb-org-server" 2> /dev/null | awk -v pkg="${package}" '($0 ~ /mongod/ ) && $0 != pkg && !seen[$0]++ {gsub(/ /, "", $0); print}' 2> /dev/null)
        fi
      fi
    done < "/tmp/EUS/mongodb/packages_list.tmp"
    if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -iq "${gr_mongod_name}" && [[ ! "${recovery_install_mongodb_version::2}" =~ (50|60|70|80) ]]; then if sed -i "s/${gr_mongod_name}/mongodb-org-server/g" /tmp/EUS/mongodb/packages_list; then echo "${gr_mongod_name}" &>> /tmp/EUS/mongodb/packages_remove_list; fi; fi
    rm --force "/tmp/EUS/mongodb/packages_list.tmp" &> /dev/null
    awk '{ if ($0 == "mongodb-server") { server_found = 1; } else if ($0 == "mongodb-server-core") { core_found = 1; } if (!found_both) { original[NR] = $0; } } END { if (server_found && core_found) { found_both = 1; printed_server = 0; printed_core = 0; for (i = 1; i <= NR; i++) { if (original[i] == "mongodb-server" && !printed_server) { printed_server = 1; continue; } else if (original[i] == "mongodb-server-core" && !printed_core) { printed_core = 1; print "mongodb-server"; } print original[i]; } } else { for (i = 1; i <= NR; i++) { print original[i]; } } }' /tmp/EUS/mongodb/packages_remove_list &> /tmp/EUS/mongodb/packages_remove_list.tmp && mv /tmp/EUS/mongodb/packages_remove_list.tmp /tmp/EUS/mongodb/packages_remove_list
    if grep -iq "unifi" /tmp/EUS/mongodb/packages_remove_list; then reinstall_unifi="true"; fi
    while read -r package; do
      mongodb_extra_dependencies=()
      while read -r mongodb_extra_dependency; do
        if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "${mongodb_extra_dependency}$"; then mongodb_extra_dependencies+=("${mongodb_extra_dependency}"); fi
      done < <(apt-cache rdepends "${package}" 2> /dev/null | awk -v pkg="${package}" '($0 ~ /mongodb-/ || $0 ~ /unifi/) && $0 != pkg && !seen[$0]++ {gsub(/ /, "", $0); print}' 2> /dev/null)
      if [[ "${package}" == "mongodb-org-"* ]] && dpkg -l | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $2}' | grep -ioq "mongodb-org$"; then
        for dep in "${mongodb_extra_dependencies[@]}"; do if [[ "${dep}" == "mongodb-org" ]]; then located_mongodb_org_dep="true"; break; fi; done
        if [[ "${located_mongodb_org_dep}" != "true" ]]; then mongodb_extra_dependencies+=("mongodb-org"); fi
      fi
      for dep in "${mongodb_extra_dependencies[@]}"; do
        if [[ "${dep}" == "unifi" && "${reinstall_unifi}" != 'true' ]]; then reinstall_unifi="true"; fi
        if [[ "${dep}" == "mongodb-org"* && "${glennr_compiled_mongod}" == 'true' ]]; then
          if grep -iq "${dep}" /tmp/EUS/mongodb/packages_list; then
            echo -e "$(date +%F-%T.%6N) | Located \"${dep}\" in \"/tmp/EUS/mongodb/packages_list\", removing it..." &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
            if sed -i "/^${dep}$/d" /tmp/EUS/mongodb/packages_list; then
              echo -e "$(date +%F-%T.%6N) | Successfully removed \"${dep}\" from \"/tmp/EUS/mongodb/packages_list\"!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
              echo -e "$(date +%F-%T.%6N) | Packages \"$(awk 'ORS=", " { print $0 }' /tmp/EUS/mongodb/packages_list 2> /dev/null | sed 's/, $//')\" are still in \"/tmp/EUS/mongodb/packages_list\"!" &>> "${eus_dir}/logs/mongodb-unsupported-version-change-locate.log"
            fi
          fi
        fi
      done
      if [[ "${#mongodb_extra_dependencies[@]}" -gt 0 ]]; then mongodb_extra_dependencies_message=", $(IFS=,; echo "${mongodb_extra_dependencies[*]}" | sed 's/,/, /g; s/,\([^,]*\)$/ and\1/')"; fi
      if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "${package}$"; then
        echo -e "${GRAY_R}#${RESET} Removing ${package}${mongodb_extra_dependencies_message}..."
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' remove "${package}" "${mongodb_extra_dependencies[@]}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
          echo -e "${GREEN}#${RESET} Successfully removed ${package}${mongodb_extra_dependencies_message}! \\n"
        else
          abort_reason="Failed to remove ${package}${mongodb_extra_dependencies_message} during the downgrade process."
          abort
        fi
      fi
      unset mongodb_extra_dependencies
      unset mongodb_extra_dependencies_message
    done < /tmp/EUS/mongodb/packages_remove_list
    while read -r mongodb_package; do
      if [[ "${previous_mongodb_version::2}" == "24" ]]; then
        if [[ "${mongodb_package}" == "mongodb-server" ]]; then
          manually_setmongo_last_attempt_version="true"
          mongo_last_attempt_version="2.6"
          mongo_last_attempt_type="server"
          mongo_last_attempt
          if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then abort_reason="Failed to install mongodb-server through mongo_last_attempt function during the MongoDB Downgrade process."; abort_function_skip_reason="true"; abort; fi
        elif [[ "${mongodb_package}" == "mongodb-clients" ]]; then
          manually_setmongo_last_attempt_version="true"
          mongo_last_attempt_version="2.6"
          mongo_last_attempt_type="clients"
          mongo_last_attempt
          if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then abort_reason="Failed to install mongodb-clients through mongo_last_attempt function during the MongoDB Downgrade process."; abort_function_skip_reason="true"; abort; fi
        fi
      else
        echo -e "${GRAY_R}#${RESET} Downgrading ${mongodb_package}..."
        if [[ "${mongodb_package}" =~ (mongod-armv8|mongod-amd64) ]]; then unset mongodb_version_with_equal; else mongodb_version_with_equal="${install_mongodb_version_with_equality_sign}"; fi
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${mongodb_version_with_equal}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
          echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package} to version ${install_mongodb_version}! \\n"
        else
          check_unmet_dependencies
          broken_packages_check
          attempt_recover_broken_packages
          add_apt_option_no_install_recommends="true"; get_apt_options
          check_dpkg_lock
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${mongodb_version_with_equal}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
            echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package} to version ${install_mongodb_version}! \\n"
          else
            try_different_mongodb_repo="true"
            skip_mongodb_org_v="true"
            add_mongodb_repo
            check_dpkg_lock
            if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${mongodb_version_with_equal}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
              echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package} to version ${install_mongodb_version}! \\n"
            else
              try_http_mongodb_repo="true"
              skip_mongodb_org_v="true"
              add_mongodb_repo
              check_dpkg_lock
              if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${mongodb_version_with_equal}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
                echo -e "${GREEN}#${RESET} Successfully downgraded ${mongodb_package} to version ${install_mongodb_version}! \\n"
              else
                abort_reason="Failed to downgrade ${mongodb_package} from version ${mongodb_org_version} to ${install_mongodb_version}."
                abort
              fi
            fi
          fi
          get_apt_options
        fi
      fi
      echo -e "${GRAY_R}#${RESET} Preventing ${mongodb_package} from upgrading..."
      if echo "${mongodb_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"; then
        echo -e "${GREEN}#${RESET} Successfully prevented ${mongodb_package} from upgrading! \\n"
      else
        echo -e "${RED}#${RESET} Failed to prevent ${mongodb_package} from upgrading...\\n"
      fi
    done < /tmp/EUS/mongodb/packages_list
    sleep 2
    rm --force /tmp/EUS/mongodb/packages_list &> /dev/null
    if [[ -n "${mongodb_add_repo_downgrade_variable}" ]]; then
      unset "${mongodb_add_repo_downgrade_variable}"
      unset mongodb_downgrade_process
    else
      unset add_mongodb_44_repo
    fi
    if [[ "${reinstall_unifi}" == 'true' ]]; then
      reinstall_unifi_version="$(head -n1 /usr/lib/unifi/data/db/version | sed 's/[^0-9.]//g' 2> /dev/null)"
      if [[ -z "${reinstall_unifi_version}" ]]; then reinstall_unifi_version="$(dpkg-query --showformat='${version}' --show unifi 2> /dev/null | awk -F '[-]' '{print $1}')"; fi
      if [[ "$(curl "${curl_argument[@]}" https://api.glennr.nl/api/application-release?status 2> /dev/null | jq -r '.[]' 2> /dev/null)" == "OK" ]]; then
        fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${reinstall_unifi_version}${unifi_core_glennr_api}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        fw_update_gr_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${reinstall_unifi_version}&server=archive${unifi_core_glennr_api}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${reinstall_unifi_version}${unifi_core_glennr_api}" | jq -r '.sha256sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
      if [[ -z "${fw_update_dl_link}" ]]; then
        fw_update_dl_link="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~$(awk -F'.' '{print $1}' <<< "${reinstall_unifi_version}")&filter=eq~~version_minor~~$(awk -F'.' '{print $2}' <<< "${reinstall_unifi_version}")&filter=eq~~version_patch~~$(awk -F'.' '{print $3}' <<< "${reinstall_unifi_version}")&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~$(awk -F'.' '{print $1}' <<< "${reinstall_unifi_version}")&filter=eq~~version_minor~~$(awk -F'.' '{print $2}' <<< "${reinstall_unifi_version}")&filter=eq~~version_patch~~$(awk -F'.' '{print $3}' <<< "${reinstall_unifi_version}")&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].sha256_checksum" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
      if [[ -n "${fw_update_gr_dl_link}" ]]; then
        fw_update_dl_links=("${fw_update_dl_link}" "${fw_update_gr_dl_link}")
      else
        fw_update_dl_links=("${fw_update_dl_link}")
      fi
      for fw_update_dl_link in "${fw_update_dl_links[@]}"; do
        eus_tmp_deb_name="${unifi_deb_file_name}_${reinstall_unifi_version}"
        eus_tmp_deb_var="unifi_temp"
        eus_tmp_directory_check
        echo -e "$(date +%F-%T.%6N) | Downloading ${fw_update_dl_link} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi-download.log"
        if [[ "${net_application_download_message_printed}" != 'true' ]]; then echo -e "${GRAY_R}#${RESET} Downloading UniFi Network Application version ${reinstall_unifi_version}..."; net_application_download_message_printed="true"; fi
        if curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
          if command -v sha256sum &> /dev/null; then
            if [[ "$(sha256sum "$unifi_temp" | awk '{print $1}')" != "${fw_update_dl_link_sha256sum}" ]]; then
              if curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
                if [[ "$(sha256sum "$unifi_temp" | awk '{print $1}')" != "${fw_update_dl_link_sha256sum}" ]]; then
                  continue
                fi
              fi
            fi
          elif command -v dpkg-deb &> /dev/null; then
            if ! dpkg-deb --info "${unifi_temp}" &> /dev/null; then
              if curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${fw_update_dl_link}" &>> "${eus_dir}/logs/unifi-download.log"; then
                if ! dpkg-deb --info "${unifi_temp}" &> /dev/null; then
                  echo -e "$(date +%F-%T.%6N) | The file downloaded via ${fw_update_dl_link} was not a debian file format..." &>> "${eus_dir}/logs/unifi-download.log"
                  continue
                fi
              fi
            fi
          fi
          echo -e "${GREEN}#${RESET} Successfully downloaded UniFi Network Application version ${reinstall_unifi_version}! \\n"; unifi_downloaded="true"; unset net_application_download_message_printed; break
        else
          continue
        fi
      done
      if [[ "${unifi_downloaded}" == 'true' ]]; then
        unset unifi_downloaded
        first_digit_unifi="$(echo "${reinstall_unifi_version}" | cut -d'.' -f1)"
        second_digit_unifi="$(echo "${reinstall_unifi_version}" | cut -d'.' -f2)"
        third_digit_unifi="$(echo "${reinstall_unifi_version}" | cut -d'.' -f3)"
        java_install_check
        unifi_dependencies_check
        unifi_deb_package_modification
        ignore_unifi_package_dependencies
        echo -e "${GRAY_R}#${RESET} Re-installing UniFi Network Application version ${reinstall_unifi_version}..."
        check_dpkg_lock
        echo "unifi unifi/has_backup boolean true" 2> /dev/null | debconf-set-selections
        # shellcheck disable=SC2086
        if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i ${dpkg_ignore_depends_flag} "${unifi_temp}" &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then
          echo -e "${GREEN}#${RESET} Successfully re-installed UniFi Network Application version ${reinstall_unifi_version}! \\n"
          get_unifi_version
        else
          abort_reason="Failed to reinstall UniFi Network Application ${reinstall_unifi_version} during the MongoDB Downgrade process."
          abort
        fi
      else
        abort_reason="Failed to download UniFi Network Application version ${reinstall_unifi_version} during the MongoDB Downgrade process."
        abort
      fi
    fi
    get_unifi_api_ports
    get_unifi_application_status
    if [[ "${application_up}" == 'true' ]]; then compress_and_relocate_database_recovery_logs; fi
    if [[ "${unset_mongo_version_locked}" == 'true' ]]; then unset mongo_version_locked; fi
    if [[ -n "${original_previous_mongodb_version}" ]]; then previous_mongodb_version="${original_previous_mongodb_version}"; fi
    if [[ -n "${original_previous_mongodb_version_with_dot}" ]]; then previous_mongodb_version_with_dot="${original_previous_mongodb_version_with_dot}"; fi
    if [[ "${unset_mongodb_org_v}" == 'true' ]]; then get_mongodb_org_v; fi
    reverse_check_add_mongodb_repo_variable
    if "$(which dpkg)" -l unifi 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      echo -e "${GRAY_R}#${RESET} Restarting the UniFi Network Application..."
      if [[ "${limited_functionality}" == 'true' ]]; then
        if service unifi restart &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then echo -e "${GREEN}#${RESET} Successfully restarted the UniFi Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to restart the UniFi Network Application... \\n"; fi
      else
        if systemctl restart unifi &>> "${eus_dir}/logs/mongodb-unsupported-version-change.log"; then echo -e "${GREEN}#${RESET} Successfully restarted the UniFi Network Application! \\n"; else echo -e "${RED}#${RESET} Failed to restart the UniFi Network Application... \\n"; fi
      fi
    fi
  fi
fi

script_cleanup() {
  rm --force "${unifi_api_cookie}" &> /dev/null
  rm -rf /tmp/EUS &> /dev/null
}

prevent_unifi_upgrade() {
  if [[ "${unifi_core_runnable_system}" == 'true' ]]; then return 0; fi
  if [[ "${prevented_unifi}" != 'true' ]]; then
    header
    echo -e "${GRAY_R}#${RESET} Preventing Ubiquiti/UniFi package(s) from upgrading!"
    echo -e "${GRAY_R}#${RESET} These changes will be reverted when the script finishes. \\n"
    while read -r service; do
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Preventing ${service} from upgrading..."
      if echo "${service} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"; then echo -e "${GREEN}#${RESET} Successfully prevented ${service} from upgrading! \\n"; prevented_unifi="true"; else echo -e "${RED}#${RESET} Failed to prevented ${service} from upgrading...\\n"; fi
    done < <("$(which dpkg)" -l | awk '/unifi/ {print $2}' | awk -F '[:]' '{print $1}')
    sleep 3
    return
  fi
  if [[ "${prevented_unifi}" == 'true' ]]; then
    while read -r service; do
      check_dpkg_lock
      echo "${service} install" | "$(which dpkg)" --set-selections 2> /dev/null
    done < <("$(which dpkg)" -l | awk '/unifi/ {print $2}' | awk -F '[:]' '{print $1}')
    unset prevented_unifi
  fi
}

if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -iq "${gr_mongod_name}"; then
  prevent_mongodb_org_server_install
else
  if [[ -e "/etc/apt/preferences.d/eus_prevent_install_mongodb-org-server" ]]; then rm --force "/etc/apt/preferences.d/eus_prevent_install_mongodb-org-server"; fi
fi

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                            Variables                                                                                            #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

get_unifi_version
get_mongodb_org_v

# Supported MongoDB Version
get_mongo_version_max() {
  mongo_version_max="36"
  mongo_version_max_with_dot="3.6"
  if [[ "${first_digit_unifi}" -le '5' && "${second_digit_unifi}" -le '13' ]]; then
    mongo_version_max="34"
    mongo_version_max_with_dot="3.4"
  fi
  if [[ "${first_digit_unifi}" == '5' && "${second_digit_unifi}" == '13' && "${third_digit_unifi}" -gt '10' ]]; then
    mongo_version_max="36"
    mongo_version_max_with_dot="3.6"
  fi
  if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge "5" ]]; then
    mongo_version_max="44"
    mongo_version_max_with_dot="4.4"
  fi
  if [[ "${first_digit_unifi}" -gt '8' ]] || [[ "${first_digit_unifi}" == '8' && "${second_digit_unifi}" -ge "1" ]]; then
    mongo_version_max="70"
    mongo_version_max_with_dot="7.0"
  fi
  if [[ "${first_digit_unifi}" -gt '9' ]] || [[ "${first_digit_unifi}" == '9' && "${second_digit_unifi}" -ge "0" ]]; then
    mongo_version_max="80"
    mongo_version_max_with_dot="8.0"
  fi
}
get_mongo_version_max

# Stick to 4.4 if cpu doesn't report avx support.
mongodb_avx_support_check() {
  if [[ "${mongo_version_max}" =~ (44|50|60|70|80) && "${unifi_core_system}" != 'true' ]]; then
    cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | grep -i '^model name' | cut -f 2 -d ":" | awk '{$1=$1}1')"
    if [[ -z "${cpu_model_name}" ]]; then cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | sed -n 's/^model name:[[:space:]]*//p')"; fi
    if [[ "${architecture}" == "arm64" && -n "${cpu_model_name}" ]]; then
      if grep -iqs "numa=fake\\|system_heap" /proc/cmdline; then memory_allocation_modifications="true"; fi
      cpu_model_regex="^(cortex-a55|cortex-a65|cortex-a65ae|cortex-a75|cortex-a76|cortex-a77|cortex-a78|cortex-x1|cortex-x2|cortex-x3|cortex-x4|neoverse-n1|neoverse-n2|neoverse-n3|neoverse-e1|neoverse-e2|neoverse-v1|neoverse-v2|neoverse-v3|cortex-a510|cortex-a520|cortex-a715|cortex-a720)$"
      if ! [[ "${cpu_model_name}" =~ ${cpu_model_regex} ]] || [[ "${memory_allocation_modifications}" == 'true' ]]; then
        if [[ "${mongo_version_max}" =~ (50|60|70|80) ]]; then
          while true; do
            if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "mongod-armv8" || [[ "${script_option_skip}" == 'true' ]] || [[ "${glennr_compiled_mongod}" == 'true' ]]; then
              echo -e "$(date +%F-%T.%6N) | Automatically answered \"YES\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
              mongod_armv8_installed="true"
              yes_no="y"
            else
              echo -e "${GRAY_R}----${RESET}\\n"
              if [[ "${memory_allocation_modifications}" == 'true' ]]; then
                echo -e "${YELLOW}#${RESET} The script detected system modifications that might affect memory allocation, which\\n${YELLOW}#${RESET} could result in issues with the official MongoDB package..."
              else
                echo -e "${YELLOW}#${RESET} Your CPU is no longer officially supported by MongoDB themselves..."
              fi
              read -rp $'\033[39m#\033[0m Would you like to use mongod compiled from MongoDB source code specifically for your CPU by Glenn R.? (Y/n) ' yes_no
            fi
            case "$yes_no" in
                [Yy]*|"")
                   echo -e "$(date +%F-%T.%6N) | Answered \"${yes_no}\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
                   if [[ "${mongo_version_max}" == "80" ]]; then add_mongod_80_repo="true"; elif [[ "${mongo_version_max}" == "70" ]]; then add_mongod_70_repo="true"; elif [[ "${mongo_version_max}" == "60" ]]; then add_mongod_60_repo="true"; elif [[ "${mongo_version_max}" == "50" ]]; then add_mongod_50_repo="true"; fi
                   glennr_compiled_mongod="true"
                   cleanup_unifi_repos
                   if [[ "${mongod_armv8_installed}" != 'true' ]]; then echo ""; fi
                   break;;
                [Nn]*)
                   echo -e "$(date +%F-%T.%6N) | Answered \"${yes_no}\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
                   unset add_mongodb_50_repo
                   unset add_mongodb_60_repo
                   unset add_mongodb_70_repo
                   unset add_mongodb_80_repo
                   add_mongodb_44_repo="true"
                   mongo_version_max="44"
                   mongo_version_max_with_dot="4.4"
                   mongo_version_locked="4.4.18"
                   echo ""
                   break;;
                *)
                   echo -e "$(date +%F-%T.%6N) | Invalid input \"${yes_no}\", repeating the question..." &>> "${eus_dir}/logs/avx-questionnaire.log"
                   echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"
                   sleep 3;;
            esac
            unset yes_no
          done
        else
          echo -e "$(date +%F-%T.%6N) | Did not ask the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
          unset add_mongodb_50_repo
          unset add_mongodb_60_repo
          unset add_mongodb_70_repo
          unset add_mongodb_80_repo
          add_mongodb_44_repo="true"
          mongo_version_max="44"
          mongo_version_max_with_dot="4.4"
          mongo_version_locked="4.4.18"
        fi
      fi
    else
      if [[ "${mongo_version_max}" =~ (50|60|70|80) && "${glennr_mongod_compatible}" == "true" && "${official_mongodb_compatible}" != 'true' ]]; then
        while true; do
          if "$(which dpkg)" -l | grep "^ii\\|^hi" | grep -iq "mongod-amd64" || [[ "${script_option_skip}" == 'true' ]] || [[ "${glennr_compiled_mongod}" == 'true' ]]; then
            echo -e "$(date +%F-%T.%6N) | Automatically answered \"YES\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
            mongod_amd64_installed="true"
            yes_no="y"
          else
            echo -e "${GRAY_R}----${RESET}\\n"
            echo -e "${YELLOW}#${RESET} Your CPU is no longer officially supported by MongoDB themselves..."
            read -rp $'\033[39m#\033[0m Would you like to use mongod compiled from MongoDB source code specifically for your CPU by Glenn R.? (Y/n) ' yes_no
          fi
          case "$yes_no" in
              [Yy]*|"")
                 echo -e "$(date +%F-%T.%6N) | Answered \"${yes_no}\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
                 if [[ "${mongo_version_max}" == "80" ]]; then add_mongod_80_repo="true"; elif [[ "${mongo_version_max}" == "70" ]]; then add_mongod_70_repo="true"; elif [[ "${mongo_version_max}" == "60" ]]; then add_mongod_60_repo="true"; elif [[ "${mongo_version_max}" == "50" ]]; then add_mongod_50_repo="true"; fi
                 glennr_compiled_mongod="true"
                 cleanup_unifi_repos
                 if [[ "${mongod_amd64_installed}" != 'true' ]]; then echo ""; fi
                 break;;
              [Nn]*)
                 echo -e "$(date +%F-%T.%6N) | Answered \"${yes_no}\" to the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
                 unset add_mongodb_50_repo
                 unset add_mongodb_60_repo
                 unset add_mongodb_70_repo
                 unset add_mongodb_80_repo
                 add_mongodb_44_repo="true"
                 mongo_version_max="44"
                 mongo_version_max_with_dot="4.4"
                 mongo_version_locked="4.4.18"
                 echo ""
                 break;;
              *)
                 echo -e "$(date +%F-%T.%6N) | Invalid input \"${yes_no}\", repeating the question..." &>> "${eus_dir}/logs/avx-questionnaire.log"
                 echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"
                 sleep 3;;
          esac
          unset yes_no
        done
      else
        echo -e "$(date +%F-%T.%6N) | Did not ask the Glenn R. MongoDB Compiled question." &>> "${eus_dir}/logs/avx-questionnaire.log"
        if [[ "${avx_compatible}" != 'true' ]]; then
          echo -e "$(date +%F-%T.%6N) | System is not AVX compatible." &>> "${eus_dir}/logs/avx-questionnaire.log"
          unset add_mongodb_50_repo
          unset add_mongodb_60_repo
          unset add_mongodb_70_repo
          unset add_mongodb_80_repo
          add_mongodb_44_repo="true"
          mongo_version_max="44"
          mongo_version_max_with_dot="4.4"
          mongo_version_locked="4.4.18"
        fi
      fi
    fi
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '.scripts["'"$script_name"'"].tasks += {"mongodb-avx-check ('"$(date +%s)"')": [.scripts["'"$script_name"'"].tasks["mongodb-avx-check ('"$(date +%s)"')"][0] + {"architecture":"'"${architecture}"'","CPU":"'"${cpu_model_name}"'","add_mongodb_44_repo":"'"${add_mongodb_44_repo}"'","mongo_version_max":"'"${mongo_version_max}"'","mongo_version_max_with_dot":"'"${mongo_version_max_with_dot}"'","mongo_version_locked":"'"${mongo_version_locked}"'","Official MongoDB Compatible":"'"${official_mongodb_compatible}"'","Glenn R. MongoDB":"'"${glennr_compiled_mongod}"'","Glenn R. MongoDB Compatible":"'"${glennr_mongod_compatible}"'","Memory Allocation Modifications":"'"${memory_allocation_modifications}"'"}]}' "${eus_dir}/db/db.json" > "/tmp/EUS/db-avx-debug.json"
    else
      jq --arg script_name "$script_name" --arg date_key "$(date +%s)" --arg cpu_model_name "$cpu_model_name" --arg architecture "$architecture" --arg add_mongodb_44_repo "$add_mongodb_44_repo" --arg mongo_version_max "$mongo_version_max" --arg mongo_version_max_with_dot "$mongo_version_max_with_dot" --arg mongo_version_locked "$mongo_version_locked" --arg official_mongodb_compatible "$official_mongodb_compatible" --arg glennr_compiled_mongod "$glennr_compiled_mongod" --arg glennr_mongod_compatible "$glennr_mongod_compatible" --arg memory_allocation_modifications "$memory_allocation_modifications" '.scripts[$script_name].tasks += {("mongodb-avx-check (" + $date_key + ")"): ((.scripts[$script_name].tasks["mongodb-avx-check (" + $date_key + ")"] // []) + [{"architecture": $architecture, "CPU": $cpu_model_name, "add_mongodb_44_repo": $add_mongodb_44_repo, "mongo_version_max": $mongo_version_max, "mongo_version_max_with_dot": $mongo_version_max_with_dot, "mongo_version_locked": $mongo_version_locked, "Official MongoDB Compatible": $official_mongodb_compatible, "Glenn R. MongoDB": $glennr_compiled_mongod, "Glenn R. MongoDB Compatible": $glennr_mongod_compatible, "Memory Allocation Modifications": $memory_allocation_modifications}])}' "${eus_dir}/db/db.json" > "/tmp/EUS/db-avx-debug.json"
    fi
  fi
}
mongodb_avx_support_check
mongo_command
perform_application_upgrade=""
perform_uos_upgrade=""

glennr_unifi_backup=''
executed_unifi_credentials=''
backup_location=''
unifi_write_permission=''

ubic_2fa_token=''
two_factor=''
unifi_backup_cancel=''
application_login=''
run_unifi_firmware_check='yes'

uap_custom=''
usw_custom=''
ugw_custom=''
uap_upgrade_done='no'
usw_upgrade_done='no'
ugw_upgrade_done='no'
uap_upgrade_schedule_done='no'
usw_upgrade_schedule_done='no'
ugw_upgrade_schedule_done='no'
uap_custom_upgrade_message=''
uap_upgrade_message=''
usw_custom_upgrade_message=''
usw_upgrade_message=''
ugw_custom_upgrade_message=''

# UniFi API Variables
if [[ -f "/usr/lib/unifi/data/system.properties" ]]; then
  unifi_https_port=$(grep "^unifi.https.port=" /usr/lib/unifi/data/system.properties | sed 's/unifi.https.port//g' | tr -d '="')
fi
if [[ -z "${unifi_https_port}" ]]; then
  unifi_port_https="8443"
else
  unifi_port_https="${unifi_https_port}"
fi
if "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
  unifi_os_or_network="UniFi OS"
  unifi_api_baseurl="https://localhost/proxy/network"
else
  unifi_os_or_network="UniFi Network Application"
  unifi_api_baseurl="https://localhost:${unifi_port_https}"
fi
unifi_api_cookie=$(mktemp --tmpdir=/tmp/EUS unifi_api_cookie_XXXXX)
unifi_api_curl_cmd=(curl --tlsv1 --silent --cookie "${unifi_api_cookie}" --cookie-jar "${unifi_api_cookie}" --insecure)

# UniFi Devices ( 3.7.58 )
UGW3=(UGW3) #USG3
UGW4=(UGW4) #USGP4
US24P250=(USW US8 US8P60 US8P150 US16P150 US24 US24P250 US24P500 US48 US48P500 US48P750) #USW
U7PG2=(U7LT U7LR U7PG2 U7EDU U7MSH U7MP U7IW U7IWP) #UAP-AC-Lite/LR/Pro/EDU/M/M-PRO/IW/IW-Pro
BZ2=(BZ2 BZ2LR U2O U5O) #UAP, UAP-LR, UAP-OD, UAP-OD5
U2Sv2=(U2Sv2 U2Lv2) #UAP-v2, UAP-LR-v2
U2IW=(U2IW) #UAP IW
U7P=(U7P) #UAP PRO
U2HSR=(U2HSR) #UAP OD+
U7HD=(U7HD) #UAP HD
USXG=(USXG) #USW 16 XG
U7E=(U7E U7Ev2 U7O) #UAP AC, UAP AC v2, UAP AC OD

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                                                                                                                                 #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

migration_check() {
  header
  echo -e "${GRAY_R}#${RESET} Checking Database migration process."
  echo -e "${GRAY_R}#${RESET} This can take up to 10 minutes before timing out! \\n\\n"
  read -rt 600 < <(tail -n 0 -f /usr/lib/unifi/logs/server.log | grep --line-buffered "DB migration to version (.*) is complete\\|*** Factory Default ***") && unifi_update="true" || TIMED_OUT="true"
  if [[ "${unifi_update}" == 'true' ]]; then
    unset UNIFI
    unifi=$("$(which dpkg)" -l | awk '$2 == "unifi" {print $3}' | sed 's/-.*//')
    header
    echo -e "${GRAY_R}#${RESET} UniFi Network Application DB migration was successful"
    echo -e "${GRAY_R}#${RESET} Currently your UniFi Network Application is on version ${GRAY_R}$unifi${RESET}\\n\\n"
    echo -e "${GRAY_R}#${RESET} Continuing the UniFi Network Application update! \\n\\n"
    unset unifi_update
    unset TIMED_OUT
    sleep 3
  elif [[ "${TIMED_OUT}" == 'true' ]]; then
    header_red
    echo -e "${RED}#${RESET} DB migration check timed out!"
    echo -e "${RED}#${RESET} Please contact Glenn R. (AmazedMender16) on the Community Forums! \\n\\n"
    eus_exit 1
  fi
  echo -e "\\n"
}

remove_yourself() {
  script_cleanup
  if [[ "${set_lc_all}" == 'true' ]]; then
    if [[ -n "${original_lang}" ]]; then
      export LANG="${original_lang}"
    else
      unset LANG
    fi
    if [[ -n "${original_lcall}" ]]; then
      export LC_ALL="${original_lcall}"
    else
      unset LC_ALL
    fi
  fi
  if [[ "${stopped_unattended_upgrade}" == 'true' ]]; then
    systemctl start unattended-upgrades &>> "${eus_dir}/logs/unattended-upgrades.log"
    unset stopped_unattended_upgrade
  fi
  if [[ -f "${eus_dir}/db/db.json" ]] && command -v jq >/dev/null 2>&1; then
    keep_script_on_system="$(jq -r '.database["keep-script-on-system"]' "${eus_dir}/db/db.json" 2>/dev/null)"
  fi
  if [[ "${script_option_skip}" == 'true' || "${keep_script_on_system}" == 'false' ]]; then
    if [[ -e "${script_location}" ]]; then
      rm --force "${script_location}" 2>/dev/null
    fi
  fi
}

upgrade_start() {
  local app="${1}"
  if [[ "${app}" == "network" ]]; then
    app_pretty="UniFi Network Application"
  elif [[ "${app}" == "uosserver" ]]; then
    app_pretty="UniFi OS Server"
  else
    app_pretty="Unknown"
  fi
  header
  echo -e "${GRAY_R}#${RESET} Starting the ${app_pretty} update! \\n\\n"
  sleep 2
}

christmass_new_year() {
  date_d=$(date '+%d' | sed "s/^0*//g; s/\.0*/./g")
  date_m=$(date '+%m' | sed "s/^0*//g; s/\.0*/./g")
  if [[ "${date_m}" == '12' && "${date_d}" -ge '18' && "${date_d}" -lt '26' ]]; then
    echo -e "\\n${GRAY_R}----${RESET}\\n"
    echo -e "${GRAY_R}#${RESET} GlennR wishes you a Merry Christmas! May you be blessed with health and happiness!"
    christmas_message="true"
  fi
  if [[ "${date_m}" == '12' && "${date_d}" -ge '24' && "${date_d}" -le '30' ]]; then
    if [[ "${christmas_message}" != 'true' ]]; then echo -e "\\n${GRAY_R}----${RESET}\\n"; fi
    if [[ "${christmas_message}" == 'true' ]]; then echo -e ""; fi
    date_y=$(date -d "+1 year" +"%Y")
    echo -e "${GRAY_R}#${RESET} HAPPY NEW YEAR ${date_y}"
    echo -e "${GRAY_R}#${RESET} May the new year turn all your dreams into reality and all your efforts into great achievements!"
    new_year_message="true"
  elif [[ "${date_m}" == '12' && "${date_d}" == '31' ]]; then
    if [[ "${christmas_message}" != 'true' ]]; then echo -e "\\n${GRAY_R}----${RESET}\\n"; fi
    if [[ "${christmas_message}" == 'true' ]]; then echo -e ""; fi
    date_y=$(date -d "+1 year" +"%Y")
    echo -e "${GRAY_R}#${RESET} HAPPY NEW YEAR ${date_y}"
    echo -e "${GRAY_R}#${RESET} Tomorrow, is the first blank page of a 365 page book. Write a good one!"
    new_year_message="true"
  fi
  if [[ "${date_m}" == '1' && "${date_d}" -le '5' ]]; then
    if [[ "${christmas_message}" != 'true' ]]; then echo -e "\\n${GRAY_R}----${RESET}\\n"; fi
    if [[ "${christmas_message}" == 'true' ]]; then echo -e ""; fi
    date_y=$(date '+%Y')
    echo -e "${GRAY_R}#${RESET} HAPPY NEW YEAR ${date_y}"
    echo -e "${GRAY_R}#${RESET} May this new year all your dreams turn into reality and all your efforts into great achievements"
    new_year_message="true"
  fi
}

author() {
  silent_run_apt_get_update="true"
  eus_apt_sha1_disable
  eus_tmp_directory_cleanup="true"; eus_tmp_directory_check
  check_apt_listbugs
  update_eus_db
  cleanup_codename_mismatch_repos
  if [[ "${perform_application_upgrade}" == 'true' ]]; then prevent_unifi_upgrade; fi
  christmass_new_year
  if [[ "${new_year_message}" == 'true' || "${christmas_message}" == 'true' || "${script_option_archive_alerts}" == 'true' || "${script_option_delete_events}" == 'true' ]]; then echo -e "\\n${GRAY_R}----${RESET}\\n"; fi
  if [[ "${archived_repo}" == 'true' && "${unifi_core_system}" != 'true' ]]; then echo -e "\\n${WHITE_R}----${RESET}\\n\\n${RED}#${RESET} ${RESET}System Notice: ${WHITE_R}Unsupported OS Version Detected${RESET}! \\n${RED}#${RESET} ${RESET}Your operating system release (${WHITE_R}${os_codename}${RESET}) has reached End of Life (EOL) and is no longer supported by its creators.\\n${RED}#${RESET} ${RESET}To ensure security and compatibility, please update to a more current release...\\n"; fi
  if [[ "${archived_repo}" == 'true' && "${unifi_core_system}" == 'true' && "${unifi_core_upgrade_message}" != 'true' ]]; then echo -e "\\n${GRAY_R}----${RESET}\\n\\n${RED}#${RESET} ${RESET}Please update to the latest UniFi OS Release!\\n"; fi
  if [[ "${stopped_unattended_upgrade}" == 'true' ]]; then systemctl start unattended-upgrades &>> "${eus_dir}/logs/unattended-upgrades.log"; unset stopped_unattended_upgrade; fi
  echo -e "${GRAY_R}#${RESET} ${GRAY_R}Author   |  ${WHITE_R}Glenn R.${RESET}"
  echo -e "${GRAY_R}#${RESET} ${GRAY_R}Email    |  ${WHITE_R}glennrietveld8@hotmail.nl${RESET}"
  echo -e "${GRAY_R}#${RESET} ${GRAY_R}Website  |  ${WHITE_R}https://GlennR.nl${RESET}\\n\\n"
}

backup_save_location() {
  if [[ "${backup_location}" == "custom" ]]; then
    if echo "${auto_dir}" | grep -q '/$'; then
      echo -e "${GRAY_R}#${RESET} Your UniFi Network Application backup is saved here: ${GRAY_R}${auto_dir}glennr-unifi-backups/${RESET} \\n"
    else
      echo -e "${GRAY_R}#${RESET} Your UniFi Network Application backup is saved here: ${GRAY_R}${auto_dir}/glennr-unifi-backups/${RESET} \\n"
    fi
  elif [[ "${backup_location}" == "sd_card" ]]; then
    echo -e "${GRAY_R}#${RESET} Your UniFi Network Application backup is saved here: ${GRAY_R}/data/glennr-unifi-backups/${RESET} \\n"
  elif [[ "${backup_location}" == "sd_card_unifi_os" ]]; then
    echo -e "${GRAY_R}#${RESET} Your UniFi Network Application backup is saved here: ${GRAY_R}/sdcard/glennr-unifi-backups/${RESET} \\n"
  elif [[ "${backup_location}" == "unifi_dir" ]]; then
    echo -e "${GRAY_R}#${RESET} Your UniFi Network Application backup is saved here: ${GRAY_R}/usr/lib/unifi/data/backup/glennr-unifi-backups/${RESET} \\n"
  fi
}

auto_backup_write_warning() {
  if [[ "${application_login}" == 'success' ]]; then
    autobackup_status="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_mgmt'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' 2> /dev/null | jq -r '.[]."autobackup_enabled"' 2> /dev/null)"
    if [[ "${autobackup_status}" == 'true' && "${unifi_write_permission}" == "false" ]]; then
      echo -e "${RED}#${RESET} Your autobackups path is set to '${GRAY_R}${auto_dir}${RESET}', user UniFi is not able to backup to that location.."
      echo -e "${RED}#${RESET} I recommend checking the path and make sure the user UniFi has permissions to that directory.. or use the default location. \\n"
    elif [[ "${autobackup_status}" == 'false' ]]; then
      echo -e "${RED}#${RESET} You currently don't have autobackups turned on.."
      echo -e "${RED}#${RESET} I highly recommend turning that on, let it run daily settings only backups... \\n"
    fi
  fi
}

override_inform_host() {
  header
  echo -e "${GRAY_R}#${RESET} Checking if the Hostname/IP override is turned on.."
  if [[ "$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_mgmt'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' 2> /dev/null | jq -r '.[]."override_inform_host"' 2> /dev/null)" != 'true' ]]; then
    header_red
    echo -e "${RED}#${RESET} Override Inform Host is currently disabled, I recommend turning this on when doing a mass upgrade."
    echo -e "${RED}#${RESET} The Hostname/IP needs to be accessible for all adopted devices."
    echo -e "\\n${RED}#${RESET} UniFi Network Application Settings"
    echo -e "${RED}#${RESET} Settings > System > Other Configuration > Override Inform Host"
    echo -e "\\n${RED}#${RESET} You can this turn this on right now, or continue without turning it on.\\n\\n"
    read -rp $'\033[39m#\033[0m Can we continue with the device upgrade? (Y/n) ' yes_no
    case "$yes_no" in
        [Nn]*) cancel_script;;
        *) ;;
    esac
  else
    echo -e "${GREEN}#${RESET} Hostname/IP is enabled!" && sleep 2
  fi
}

mail_server_recommendation() {
  net_check_remote_access() {
    net_remote_access_status="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_cloudaccess'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' 2> /dev/null | jq -r '.[]."enabled"' 2> /dev/null)"
  }
  net_enable_cloud_mail() {
    echo -e "${GRAY_R}#${RESET} Enabling UI Cloud Email..."
    # shellcheck disable=SC2016
    net_enable_cloud_mail_status="$("${mongocommand}" --quiet --port 27117 ace --eval ''"${mongoprefix}"'db.getCollection("setting").updateOne({key: "super_mail"}, {"$set": {provider: "cloud"}}) )' 2> /dev/null | jq -r '."modifiedCount"' 2> /dev/null)"
    if [[ "${net_enable_cloud_mail_status}" == '1' ]]; then
      echo -e "${GREEN}#${RESET} Successfully enabled UI Cloud Email! \\n"
    else
      echo -e "${RED}#${RESET} Failed to enable UI Cloud Email, please enable it yourself..."
      echo -e "${RED}#${RESET} Settings > System > Advanced > Email Services \\n"
    fi
  }
  net_mail_server_recommendation() {
    net_check_remote_access
    if [[ "${net_remote_access_status}" == 'true' ]]; then
      echo -e "${YELLOW}#${RESET} You do not have an Email Server configurated for your Network Application..."
      while true; do
        read -rp $'\033[39m#\033[0m Would you like to enable UI Cloud Email for email notifications? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"")
              net_enable_cloud_mail
              break;;
            [Nn]*)
              echo -e "${YELLOW}#${RESET} Alright... not touching your Email Server Configuration... Please configure one yourself... \\n"
              echo -e "${YELLOW}#${RESET} UniFi Network Application Settings"
              echo -e "${YELLOW}#${RESET} Settings > System > Advanced > Email Services \\n"
              break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    else
      echo -e "${YELLOW}#${RESET} You do not have an Email Server configurated... this is recommended! \\n"
      echo -e "${YELLOW}#${RESET} UniFi Network Application Settings"
      echo -e "${YELLOW}#${RESET} Settings > System > Advanced > Email Services \\n"
    fi
  }
  net_mail_provider_setting="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_mail'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' 2> /dev/null | jq -r '.[]."provider"' 2> /dev/null)"
  if [[ "${net_mail_provider_setting}" == "disabled" ]]; then
    net_mail_server_recommendation
  elif [[ "${net_mail_provider_setting}" == "smtp" && "$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_smtp'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' 2> /dev/null | jq -r '.[]."enabled"' 2> /dev/null)" != 'true' ]]; then
    net_mail_server_recommendation
  fi
}

check_mongodb_connection() {
  mongo_wait_initialize="0"
  mongo_max_wait_time="30"
  mongo_wait_interval="5"
  mongo_total_checks="$((mongo_max_wait_time / mongo_wait_interval))"
  until "${mongocommand}" --port 27117 --eval "print(\"waited for connection\")" &> /dev/null; do
    ((mongo_wait_initialize++))
    sleep "${mongo_wait_interval}"
    if [[ "${mongo_wait_initialize}" -ge "${mongo_total_checks}" ]]; then break; fi
  done
  if [[ "${mongo_wait_initialize}" -lt "${mongo_total_checks}" ]]; then
    mongodb_connected="true"
  fi
}

upgrade_finished() {
  local app="${1}"
  if [[ "${app}" == "network" ]]; then
    app_pretty="UniFi Network Application"
    upgrade_finished_version="$(dpkg-query --showformat='${version}' --show unifi 2> /dev/null | awk -F '[-]' '{print $1}')"
    if [[ "${application_login}" == 'success' ]]; then application_login_attempt; fi
    login_cleanup
  elif [[ "${app}" == "uosserver" ]]; then
    app_pretty="UniFi OS Server"
    upgrade_finished_version="$(grep -m1 -sE '^APP_VERSION=' /var/lib/uosserver/server.conf | cut -d= -f2 || grep -m1 -sE '^UOS_SERVER_VERSION=' /var/lib/uosserver/server.conf | cut -d= -f2)"
  else
    app_pretty="Unknown"
    upgrade_finished_version="Unknown"
  fi
  header
  echo -e "${GRAY_R}#${RESET} Your ${app_pretty} has been successfully updated to ${upgrade_finished_version}!"
  if [[ "${app}" == "network" ]]; then
    if [[ "${script_option_do_not_start_unifi}" == 'true' ]]; then
      echo -e "${GRAY_R}#${RESET} You've used the script option \"Do Not Start UniFi\"... Stopping the service..."
      echo -e "$(date +%F-%T.%6N) | Script option \"Do Not Start UniFi\" was used... Stopping the UniFi Network Application..." &>> "${eus_dir}/logs/script-option-do-not-start-unifi.log"
      if [[ "${limited_functionality}" == 'true' ]]; then
        if service unifi stop &>> "${eus_dir}/logs/script-option-do-not-start-unifi.log"; then echo -e "${GREEN}#${RESET} Successfully stopped service unifi! \\n"; else echo -e "${RED}#${RESET} Failed to stop service unifi..."; fi
      else
        if systemctl stop unifi &>> "${eus_dir}/logs/script-option-do-not-start-unifi.log"; then echo -e "${GREEN}#${RESET} Successfully stopped service unifi! \\n"; else echo -e "${RED}#${RESET} Failed to stop service unifi..."; fi
      fi
    fi
    backup_save_location
    check_mongodb_connection
    if [[ "${mongodb_connected}" == 'true' ]]; then
      auto_backup_write_warning
      if [[ "${first_digit_unifi}" -ge '6' ]] || [[ "${first_digit_unifi}" -ge '5' && "${second_digit_unifi}" -ge '12' ]]; then mail_server_recommendation; fi
    fi
    if [[ "${keystore_alias_checked}" == "true" ]]; then
      echo -e "\\n${GRAY_R}#${RESET} The script has detected a invalid keystore and removed it..."
    fi
  fi
  echo -e "\\n"
  author
  remove_yourself
  eus_exit 0
}

upgrade_latest() {
  local app="${1}"
  if [[ "${app}" == "network" ]]; then
    app_pretty="UniFi Network Application"
    current_version="${unifi}"
    login_cleanup
  elif [[ "${app}" == "uosserver" ]]; then
    app_pretty="UniFi OS Server"
    current_version="${uos_version}"
  else
    app_pretty="Unknown"
    current_version="Unknown"
  fi
  header
  echo -e "${GRAY_R}#${RESET} Your ${app_pretty} is already on the latest ${release_stage_friendly}! ( ${GRAY_R}${current_version}${RESET} )"
  if [[ "${app}" == "network" ]]; then
    backup_save_location
    check_mongodb_connection
    if [[ "${mongodb_connected}" == 'true' ]]; then
      auto_backup_write_warning
      if [[ "${first_digit_unifi}" -ge '6' ]] || [[ "${first_digit_unifi}" -ge '5' && "${second_digit_unifi}" -ge '12' ]]; then mail_server_recommendation; fi
    fi
  fi
  echo -e "\\n"
  author
  remove_yourself
  eus_exit 0
}

os_update_finish() {
  header
  echo -e "${GRAY_R}#${RESET} The latest patches have been successfully installed on your system! \\n\\n"
  author
  remove_yourself
  eus_exit 0
}

event_alert_archive_delete_finish() {
  header
  echo -e "${GRAY_R}#${RESET} All Alerts and Events have been successfully archived/deleted! \\n\\n"
  author
  remove_yourself
  eus_exit 0
}

devices_update_finish() {
  header
  if [[ "${uap_upgrade_done}" == 'no' ]] && [[ "${uap_upgrade_schedule_done}" == 'no' ]] && [[ "${usw_upgrade_done}" == 'no' ]] && [[ "${usw_upgrade_schedule_done}" == 'no' ]] && [[ "${ugw_upgrade_done}" == 'no' ]] && [[ "${ugw_upgrade_schedule_done}" == 'no' ]]; then
    echo -e "${GRAY_R}#${RESET} There were 0 devices to ${unifi_upgrade_devices_var_2}.. sorry :)"
  else
    if [[ "${uap_upgrade_schedule_done}" == 'yes' || "${usw_upgrade_schedule_done}" == 'yes' || "${ugw_upgrade_schedule_done}" == 'yes' ]]; then
      echo -e "${GRAY_R}#${RESET} Your UniFi devices have been scheduled to ${unifi_upgrade_devices_var_2}!"
    else
      echo -e "${GRAY_R}#${RESET} Your UniFi devices have been successfully ${unifi_upgrade_devices_var_2}d!"
    fi
  fi
  check_mongodb_connection
  if [[ "${mongodb_connected}" == 'true' ]]; then
    if [[ "${first_digit_unifi}" -ge '6' ]] || [[ "${first_digit_unifi}" -ge '5' && "${second_digit_unifi}" -ge '12' ]]; then mail_server_recommendation; fi
  fi
  echo -e "\\n"
  author
  remove_yourself
  eus_exit 0
}

cancel_script() {
  silent_run_apt_get_update="true"
  eus_apt_sha1_disable
  if [[ "${set_lc_all}" == 'true' ]]; then if [[ -n "${original_lang}" ]]; then export LANG="${original_lang}"; else unset LANG; fi; if [[ -n "${original_lcall}" ]]; then export LC_ALL="${original_lcall}"; else unset LC_ALL; fi; fi
  if [[ "${stopped_unattended_upgrade}" == 'true' ]]; then systemctl start unattended-upgrades &>> "${eus_dir}/logs/unattended-upgrades.log"; unset stopped_unattended_upgrade; fi
  if [[ "${script_option_skip}" == 'true' ]]; then
    echo -e "\\n${GRAY_R}#########################################################################${RESET}\\n"
  elif [[ "${cancel_script_without_clearing_error}" == 'true' ]]; then
    echo -e "\\n${GRAY_R}#########################################################################${RESET}\\n"
  else
    header
  fi
  if [[ "${exit_after_check_multiple_default_lan_networks}" == "true" ]]; then script_cancel_message_1="Exiting"; else script_cancel_message_1="Cancelling"; fi
  echo -e "${GRAY_R}#${RESET} ${script_cancel_message_1} the script!\\n\\n"
  author
  update_eus_db
  cleanup_codename_mismatch_repos
  remove_yourself
  eus_exit 0
}

application_startup_message() {
  header
  echo -e "${GRAY_R}#${RESET} UniFi Network Application is starting up..."
  echo -e "${GRAY_R}#${RESET} Please wait a moment.\\n\\n"
}

not_supported_version() {
  debug_check_no_upgrade
  login_cleanup
  script_cleanup
  header
  echo -e "${GRAY_R}#${RESET} Your UniFi Network Application is on a release that is not ( yet ) supported in this script."
  echo -e "${GRAY_R}#${RESET} Feel free to contact Glenn R. (AmazedMender16) on the Community Forums if you need help upgrading your UniFi Network Application.\\n"
  echo -e "${GRAY_R}#${RESET} Current version of your UniFi Network Application | ${GRAY_R}$unifi${RESET}"
  backup_save_location
  echo -e "\\n"
  eus_exit 1
}

get_sysinfo() {
  if [[ "${application_login}" == 'success' ]]; then
    if ! [[ -f /tmp/EUS/application/sysinfo ]]; then
      "${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/default/stat/sysinfo" &>> /tmp/EUS/application/sysinfo_tmp
      tr -d '[:space:]' < /tmp/EUS/application/sysinfo_tmp > /tmp/EUS/application/sysinfo
      sysinfo_version=$(grep -io '"version":".*"' /tmp/EUS/application/sysinfo | cut -d':' -f2 | cut -d'}' -f1 | tr -d '"' | cut -d'.' -f1-2 | tr -d '.')
    fi
   else
    sysinfo_version=$("$(which dpkg)" -l | awk '$2 == "unifi" {print $3}' | sed 's/-.*//' | cut -d'.' -f1-2 | tr -d '.')
  fi
}

old_systemd_version_check() {
  if [[ "${first_digit_unifi}" == '6' && "${second_digit_unifi}" -ge '4' ]] || [[ "${first_digit_unifi}" -ge '7' ]]; then old_systemd_unifi_check_passed="true"; fi
  if [[ "$(dpkg-query --showformat='${version}' --show systemd 2> /dev/null | awk -F '[.-]' '{print $1}')" -lt "231" && "${old_systemd_unifi_check_passed}" == 'true' ]]; then
    old_systemd_version="true"
    if ! [[ -d "/etc/systemd/system/unifi.service.d/" ]]; then eus_directory_location="/etc/systemd/system"; eus_create_directories "unifi.service.d"; fi
    unifi_helpers="$(grep -s "unifi-network-service-helper" /lib/systemd/system/unifi.service | grep "=+" | while read -r helper; do echo "${helper//+/}"; done)"
    if echo -e "[Service]\nPermissionsStartOnly=true\nExecStartPre=/usr/sbin/unifi-network-service-helper create-dirs\n${unifi_helpers}" &> /etc/systemd/system/unifi.service.d/override.conf; then
      daemon_reexec
      systemctl daemon-reload &>> "${eus_dir}/logs/old-systemd.log"
      systemctl reset-failed unifi.service &>> "${eus_dir}/logs/old-systemd.log"
    fi
    if [[ "${limited_functionality}" == 'true' ]]; then
      if service unifi restart &>> "${eus_dir}/logs/old-systemd.log"; then old_systemd_version_check_unifi_restart="true"; fi
    else
      if systemctl restart unifi &>> "${eus_dir}/logs/old-systemd.log"; then old_systemd_version_check_unifi_restart="true"; fi
    fi
  elif [[ "$(dpkg-query --showformat='${version}' --show systemd 2> /dev/null | awk -F '[.-]' '{print $1}')" -lt "238" && "$(dpkg-query --showformat='${version}' --show systemd 2> /dev/null | awk -F '[.-]' '{print $1}')" -gt "231" && "${old_systemd_unifi_check_passed}" == 'true' ]]; then
    old_systemd_version="true"
    if ! [[ -d "/etc/systemd/system/unifi.service.d/" ]]; then eus_directory_location="/etc/systemd/system"; eus_create_directories "unifi.service.d"; fi
    if echo -e "[Service]\nPermissionsStartOnly=true\nExecStartPre=/usr/sbin/unifi-network-service-helper create-dirs" &> /etc/systemd/system/unifi.service.d/override.conf; then
      daemon_reexec
      systemctl daemon-reload &>> "${eus_dir}/logs/old-systemd.log"
      systemctl reset-failed unifi.service &>> "${eus_dir}/logs/old-systemd.log"
    fi
    if [[ "${limited_functionality}" == 'true' ]]; then
      if service unifi restart &>> "${eus_dir}/logs/old-systemd.log"; then old_systemd_version_check_unifi_restart="true"; fi
    else
      if systemctl restart unifi &>> "${eus_dir}/logs/old-systemd.log"; then old_systemd_version_check_unifi_restart="true"; fi
    fi
  fi
}

check_service_timeoutsec_increase() {
  current_timeoutsec_value="$(grep -si "TimeoutSec" /etc/systemd/system/unifi.service.d/override.conf /lib/systemd/system/unifi.service 2> /dev/null | sed 's/ *TimeoutSec *= *\([0-9]*\)min/\1/g' | awk -F: '{print $2}' | sort -n | tail -n 1)"
  if [[ -z "${current_timeoutsec_value}" ]]; then current_timeoutsec_value="15"; fi
  if [[ "${limited_functionality}" != 'true' ]]; then
    if [[ "${mongodb_upgrade_started_success_value}" != 'true' ]]; then unifi_data_size="$("${mongocommand}" --quiet --port 27117 ace --eval "var stats = db.stats(); print(Math.floor(stats.dataSize / (1024 * 1024 * 1024)))" 2> /dev/null)"; fi
    if ! [[ "${unifi_data_size}" =~ ^[0-9]+$ ]]; then unifi_data_size="$(du -s /usr/lib/unifi/data/db | awk '{print int($1 / (1024 * 1024))}')"; fi
    if [[ "${unifi_data_size}" -ge "5" ]]; then
      timeoutsec_value="$((unifi_data_size * 2 + 5))"
      if [[ "${timeoutsec_value}" -gt "15" && "${current_timeoutsec_value}" != "${timeoutsec_value}" ]]; then
        current_timeoutsec_value="${timeoutsec_value}"
        echo -e "$(date +%F-%T.%6N:%S) | MongoDB dataSize is ${unifi_data_size}, increasing TimeoutSec to ${timeoutsec_value}" &>> "${eus_dir}/logs/unifi-service-timeoutsec-increase.log"
        if ! [[ -d "/etc/systemd/system/unifi.service.d/" ]]; then eus_directory_location="/etc/systemd/system"; eus_create_directories "unifi.service.d"; fi
        if grep -siq "^\[Service\]" /etc/systemd/system/unifi.service.d/override.conf; then
          if grep -siq "^TimeoutSec" /etc/systemd/system/unifi.service.d/override.conf; then
            sed -i "s/^TimeoutSec=.*/TimeoutSec=${timeoutsec_value}min/" /etc/systemd/system/unifi.service.d/override.conf
          else
            sed -i "/^\[Service\]/a TimeoutSec=${timeoutsec_value}min" /etc/systemd/system/unifi.service.d/override.conf
          fi
        else
          echo -e "[Service]\nTimeoutSec=${timeoutsec_value}min" | tee /etc/systemd/system/unifi.service.d/override.conf &> /dev/null
        fi
        systemctl daemon-reload &> /dev/null
        systemctl reset-failed unifi.service &> /dev/null
      fi
    fi
  fi
  if [[ "${current_timeoutsec_value}" -gt "60" ]]; then
    unifi_upgrade_estimate_duration_hours="$((current_timeoutsec_value / 60))"
    if [[ "${unifi_upgrade_estimate_duration_hours}" -gt "1" ]]; then unifi_upgrade_estimate_duration_hours_variable="hours"; else unifi_upgrade_estimate_duration_hours_variable="hour"; fi
    unifi_upgrade_estimate_duration_minutes="$((current_timeoutsec_value % 60))"
    if [[ "${unifi_upgrade_estimate_duration_minutes}" -gt "1" ]]; then unifi_upgrade_estimate_duration_minutes_variable="minutes"; else unifi_upgrade_estimate_duration_minutes_variable="minute"; fi
    if [[ "${unifi_upgrade_estimate_duration_minutes}" -gt "0" ]]; then
      unifi_upgrade_estimate_duration="${unifi_upgrade_estimate_duration_hours} ${unifi_upgrade_estimate_duration_hours_variable} and ${unifi_upgrade_estimate_duration_minutes} ${unifi_upgrade_estimate_duration_minutes_variable}"
    else
      unifi_upgrade_estimate_duration="${unifi_upgrade_estimate_duration_hours} ${unifi_upgrade_estimate_duration_minutes_variable}"
    fi
  else
    unifi_upgrade_estimate_duration="${current_timeoutsec_value} minutes"
  fi
}

check_service_overrides() {
  if [[ "${limited_functionality}" != 'true' ]]; then
    if [[ -e "/etc/systemd/system/unifi.service" ]] || [[ -e "/etc/systemd/system/unifi.service.d/" ]]; then
      echo -e "${GRAY_R}#${RESET} UniFi Network Application service overrides detected... Removing them..."
      unifi_override_version="$(dpkg-query -W -f='${Version}' unifi 2>/dev/null | cut -d'-' -f1)"
      if [[ -z "${unifi_override_version}" ]]; then unifi_override_version="unknown-$(date +%s)"; fi
      eus_create_directories "unifi-service-overrides/${unifi_override_version}"
      if [[ -d "${eus_dir}/unifi-service-overrides/${unifi_override_version}/" ]]; then
        if [[ -e "/etc/systemd/system/unifi.service" ]]; then
          mv "/etc/systemd/system/unifi.service" "${eus_dir}/unifi-service-overrides/${unifi_override_version}/unifi.service" &>> "${eus_dir}/logs/service-override.log"
        fi
        if [[ -e "/etc/systemd/system/unifi.service.d/" ]]; then
          while read -r override_file; do
            override_file_name="$(basename "${override_file}")"
            if mv "${override_file}" "${eus_dir}/unifi-service-overrides/${unifi_override_version}/${override_file_name}" &>> "${eus_dir}/logs/service-override.log"; then moved_service_override_files="true"; fi
          done < <(find /etc/systemd/system/unifi.service.d/ -type f 2> /dev/null)
        fi
      fi
      if [[ "$(dpkg-query --showformat='${version}' --show systemd 2> /dev/null | awk -F '[.-]' '{print $1}')" -ge "230" ]]; then
        if systemctl revert unifi &>> "${eus_dir}/logs/service-override.log"; then
          echo -e "${GREEN}#${RESET} Successfully reverted the UniFi Network Application service overrides! \\n"
          check_service_overrides_reverted="true"
        else
          echo -e "${RED}#${RESET} Failed to revert the UniFi Network Application service overrides...\\n"
        fi
      else
        if [[ "${moved_service_override_files}" == "true" ]]; then
          if [[ -e /etc/systemd/system/unifi.service.d/override.conf ]]; then
            if rm --force /etc/systemd/system/unifi.service.d/override.conf &>> "${eus_dir}/logs/service-override.log"; then
              echo -e "${GREEN}#${RESET} Successfully reverted the UniFi Network Application service overrides! \\n"
              check_service_overrides_reverted="true"
            else
              echo -e "${RED}#${RESET} Failed to revert the UniFi Network Application service overrides...\\n"
            fi
          fi
        else
          echo -e "${GREEN}#${RESET} Successfully reverted the UniFi Network Application service overrides! \\n"
          check_service_overrides_reverted="true"
        fi
      fi
      if [[ "${check_service_overrides_reverted}" == 'true' ]]; then systemctl daemon-reload &>> "${eus_dir}/logs/service-override.log"; fi
      sleep 3
    fi
  fi
}

db_version_check() {
  if [[ -z "$(cat "$(readlink -f /usr/lib/unifi/data/db/version)")" ]]; then
    "$(which dpkg)" -l unifi | tail -n1 |  awk '{print $3}' | cut -d'-' -f1 &> "$(readlink -f /usr/lib/unifi/data/db/version)"
  fi
}

keystore_alias_check() {
  if [[ -n "$(command -v keytool)" ]]; then
    if keytool -v -list -keystore /usr/lib/unifi/data/keystore -deststorepass aircontrolenterprise -alias unifi 2> /dev/null | grep -ioq "alias.*unifi.*does not exist"; then
      mv /usr/lib/unifi/data/keystore "/usr/lib/unifi/data/keystore.EUS_detected_invalid_$(date +%Y%m%d_%H%M_%S%N)"
      echo -e "$(date +%F-%T.%6N:%S) | Invalid keystore detected... unifi alias missing!" &>> "${eus_dir}/logs/keystore-alias-check.log"
      keystore_alias_checked="true"
    fi
  fi
}

unifi_autobackup_dir_check() {
  unifi_autobackup_dir="$(grep "^autobackup.dir" /usr/lib/unifi/data/system.properties 2> /dev/null | sed 's/autobackup.dir=//g')"
  if [[ -z "${unifi_autobackup_dir}" ]]; then unifi_autobackup_dir="/usr/lib/unifi/data/backup/autobackup"; fi
  if ! [[ -d "${unifi_autobackup_dir}" ]]; then install -d -m 0755 -o unifi -g unifi "${unifi_autobackup_dir}" &>> "${eus_dir}/logs/unifi-autbackup-dir-check.log"; fi
}

system_properties_check() {
  if [[ -e "/usr/lib/unifi/data/system.properties" ]]; then
    # Remove any duplicates.
    if grep -qE 'unifi\.x(m[xs]|ss)=[0-9]*+' "/usr/lib/unifi/data/system.properties"; then
      cp /usr/lib/unifi/data/system.properties "/usr/lib/unifi/data/system.properties-eus-recovery-$(date +%Y%m%d_%H%M_%s)" &>> "${eus_dir}/logs/system-properties-update.log"
      if sed -i -e '0,/^unifi\.xms=/!{s/^unifi\.xms=.*//}' -e '0,/^unifi\.xmx=/!{s/^unifi\.xmx=.*//}' -e '0,/^unifi\.xss=/!{s/^unifi\.xss=.*//}' -e '/^$/d' "/usr/lib/unifi/data/system.properties"; then
        echo "Corrected unifi.xmx, unifi.xms, and unifi.xss patterns in system.properties" &>> "${eus_dir}/logs/system-properties-update.log"
        chown -R unifi:unifi /usr/lib/unifi/data/system.properties
      fi
    fi
    # Remove any invalid entries.
    if grep -qE 'unifi\.x(m[xs]|ss)=[0-9]*[A-Za-z]+' "/usr/lib/unifi/data/system.properties"; then
      cp /usr/lib/unifi/data/system.properties "/usr/lib/unifi/data/system.properties-eus-recovery-$(date +%Y%m%d_%H%M_%s)" &>> "${eus_dir}/logs/system-properties-update.log"
      if sed -i 's/\(unifi\.\(xmx\|xms\|xss\)=\)\([0-9]\+\)[A-Za-z]*/\1\3/' "/usr/lib/unifi/data/system.properties"; then
        echo "Corrected unifi.xmx, unifi.xms, and unifi.xss patterns in system.properties" &>> "${eus_dir}/logs/system-properties-update.log"
        chown -R unifi:unifi /usr/lib/unifi/data/system.properties
      fi
    fi
  fi
}

cleanup_backup_files() {
  if [[ "$(find "${cleanup_backup_files_dir}" -maxdepth 1 -type f -name "*.unf" | wc -l)" -gt '5' ]]; then
    unifi_script_backup_free_up="0"
    while read -r unifi_script_backup_oldest_file; do
      unifi_script_backup_oldest_file_size="$(stat -c %s "${unifi_script_backup_oldest_file}")"
      unifi_script_backup_free_up="$((unifi_script_backup_free_up + unifi_script_backup_oldest_file_size))"
    done < <(find "${cleanup_backup_files_dir}" -maxdepth 1 -type f -name "*.unf" -exec stat -c '%X %n' {} \; | sort -nr | awk 'NR>5 {print $2}')
    unifi_script_backup_amount_oldest_files="$(find "${cleanup_backup_files_dir}" -maxdepth 1 -type f -name "*.unf" -exec stat -c '%X %n' {} \; | sort -nr | awk 'NR>5 {print $2}' | wc -l)"
    if [[ "${unifi_script_backup_amount_oldest_files}" -gt '1' ]]; then unifi_script_backup_text_1="s"; unifi_script_backup_text_2="these"; else unifi_script_backup_text_2="this"; fi
    if [[ "${cleanup_backup_files_during_mongodb_upgrade}" != 'true' ]]; then header; else echo ""; fi
    echo -e "${GRAY_R}#${RESET} The script has detected ${unifi_script_backup_amount_oldest_files} old backup file${unifi_script_backup_text_1}, erasing ${unifi_script_backup_text_2} older backup${unifi_script_backup_text_1} will free up $(echo "${unifi_script_backup_free_up}" | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') on your disk."
    while true; do
      read -rp $'\033[39m#\033[0m The script will keep the latest 5 backup files, do you want to free up the disk space? (y/N) ' yes_no
      case "$yes_no" in
          [Yy]*)
            if [[ "${cleanup_backup_files_during_mongodb_upgrade}" != 'true' ]]; then header; else echo ""; fi
            echo -e "${GRAY_R}#${RESET} Erasing ${unifi_script_backup_amount_oldest_files} backup file${unifi_script_backup_text_1}..."
            if find "${cleanup_backup_files_dir}" -type f -name "*.unf" -exec stat -c '%X %n' {} \; | sort -nr | awk 'NR>5 {print $2}' | xargs rm --force; then
              echo -e "${GREEN}#${RESET} Successfully deleted the old backup file${unifi_script_backup_text_1}! \\n"
            else
              echo -e "${RED}#${RESET} Failed to delete the old backup file${unifi_script_backup_text_1}... \\n"
            fi
            sleep 2
            if [[ "${cleanup_backup_files_during_mongodb_upgrade}" == 'true' ]]; then cleanup_backup_files_during_mongodb_upgrade_complete="true"; fi
            break;;
          [Nn]*|"")
            echo -e "\\n${GRAY_R}#${RESET} Alright! the script will keep the backups on your system! \\n\\n"
            sleep 2
            break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  fi
}

monitor_update_progress_pid() {
  get_unifi_api_ports
  while kill -0 "${1}" 2>/dev/null; do
    monitor_update_progress_pid_database_status="$(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."db_migrating"' 2> /dev/null | sed '/null/d')"
    if [[ -z "${monitor_update_progress_pid_database_status}" ]]; then monitor_update_progress_pid_database_status="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."db_migrating"' 2> /dev/null | sed '/null/d')"; fi
    if [[ "${monitor_update_progress_pid_database_status}" == 'true' ]]; then
      unifi_update_process="$(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."app_context_message"' 2> /dev/null | sed '/null/d')"
      if [[ -z "${unifi_update_process}" ]]; then unifi_update_process="$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."app_context_message"' 2> /dev/null | sed '/null/d')"; fi
      if [[ -n "${unifi_update_process}" ]]; then
        if [[ "${database_migration_message}" != 'true' ]]; then echo -e "\\n${GRAY_R}#${RESET} Database Migration in progress..."; database_migration_message="true"; fi
        echo -ne "\033[K${GRAY_R}#${RESET} ${unifi_update_process}...\\r"
      fi
    fi
    sleep 3
  done
  echo ""
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                          Script options                                                                                         #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

only_archive_or_delete() {
  mongodb_server_version=$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')
  header
  if [[ "${script_option_archive_alerts}" == 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} Archiving the Alerts..."
    if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
      # shellcheck disable=SC2016
      modified_count="$("${mongocommand}" --quiet --port 27117 ace --eval ''"${mongoprefix}"'db.alarm.updateMany({},{"$set": {"archived": true}}) )' | jq '."modifiedCount"')"
      echo -e "${GREEN}#${RESET} Successfully archived ${modified_count} Alerts..."
    else
      # shellcheck disable=SC2016
      "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.update({},{$set: {"archived": true}},{multi: true})' | awk '{ nModified=$10 ; print "\033[1;32m#\033[0m Successfully archived " nModified " Alerts" }' # nModified
    fi
    echo -e "\\n"
  fi
  if [[ "${script_option_delete_events}" == 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} Deleting all Alerts..."
    if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
      deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alarm.deleteMany({}) )" | jq '."deletedCount"')"
      echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} Alerts..."
    else
      # shellcheck disable=SC2016
      "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " Alerts" }' # nRemoved
    fi
    echo -e "\\n"
  fi
  author
  remove_yourself
  eus_exit 0
}

if [[ "${script_option_archive_alerts}" == 'true' || "${script_option_delete_events}" == 'true' ]]; then only_archive_or_delete; fi

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                  UniFi API Login/Logout/Cleanup                                                                                 #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

mask_partial() {
  local s="$1" keep="${2:-2}"
  local len=${#s}
  if [[ -z "${s}" ]]; then
    echo ""
    return
  fi
  if (( len <= keep * 2 )); then
    echo "${s:0:1}***"
  else
    echo "${s:0:keep}***${s: -keep}"
  fi
}

mask_email() {
  local addr="$1"
  if [[ -z "${addr}" ]]; then
    echo ""
    return
  fi
  echo "${addr}" | perl -pe 's/^([^@]{1,2})[^@]*(\@.+)$/$1......$2/'
}

log_username() {
  local u="$1"
  if [[ -z "${u}" ]]; then
    echo ""
    return
  fi
  if [[ "${u}" == *"@"* ]]; then
    mask_email "${u}"
  else
    mask_partial "${u}"
  fi
}

redact_login_response() {
  # Strips real secrets/credentials (password, MFA cookie, session tokens,
  # phone number) completely, and partially masks PII (emails, names,
  # usernames) so entries stay traceable without exposing full details.
  perl -pe '
    BEGIN {
      sub mask_val {
        my ($s) = @_;
        return $s if length($s) == 0;
        if ($s =~ /^([^@]{1,2})[^@]*(\@.+)$/) { return "$1......$2"; }
        my $len = length($s);
        return substr($s,0,1)."***" if $len <= 4;
        return substr($s,0,2)."***".substr($s,-2);
      }
    }
    s/"password":"[^"]*"/"password":"[REDACTED]"/g;
    s/"mfa_cookie":"[^"]*"/"mfa_cookie":"[REDACTED]"/g;
    s/"mfaCookie":"[^"]*"/"mfaCookie":"[REDACTED]"/g;
    s/"phone_number":"[^"]*"/"phone_number":"[REDACTED]"/g;
    s/"deviceToken":"[^"]*"/"deviceToken":"[REDACTED]"/g;
    s/("ssoAuth":\{[^}]*"value":")[^"]*(")/$1\[REDACTED\]$2/g;
    s/"previous_full_name":\[([^\]]*)\]/qq{"previous_full_name":[} . join(",", map { my $x=$_; $x=~s{^"|"$}{}g; qq{"} . mask_val($x) . qq{"} } split(\/,\/, $1)) . qq{]}/ge;
    s/"(email|ubic_name|user_email|sso_account|first_name|last_name|full_name|sso_username)":"([^"]*)"/qq{"$1":"} . mask_val($2) . qq{"}/ge;
  '
}

username_text() {
  header
  if [[ "${unifi_core_system}" == 'true' ]]; then
    echo -e "${YELLOW}#${RESET} Please use the Owner or any other Super Administrator account."
  else
    echo -e "${YELLOW}#${RESET} Please use your Super Administrator credentials."
  fi
  echo -e "${YELLOW}#${RESET} The credentials will only be used to login to your application installation ( api ), the credentials will not be saved."
  echo -e "\\n${GRAY_R}---${RESET}\\n"
  if [[ "${unifi_core_system}" == 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} What is your UniFi OS Username?\\n\\n"
  else
    echo -e "${GRAY_R}#${RESET} What is your UniFi Network Application Username?\\n\\n"
  fi
}

password_text() {
  header
  if [[ "${unifi_core_system}" == 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} What is your UniFi OS Password?\\n\\n"
  else
    echo -e "${GRAY_R}#${RESET} What is your UniFi Network Application Password?\\n\\n"
  fi
}

two_factor_request() {
  echo -e "${GRAY_R}#${RESET} Insert your 2FA token ( 6 Digits Token )\\n\\n"
  read -rp $' 2FA Token:\033[39m ' ubic_2fa_token
  if [[ -z "$ubic_2fa_token" ]]; then
    header_red
    echo -e "${GRAY_R}#${RESET} 2FA Token can't be blank...\\n\\n"
    sleep 3
    unset ubic_2fa_token
    read -rp $' 2FA Token:\033[39m ' ubic_2fa_token
  else
    header
    echo -e "${GRAY_R}#${RESET} Attempting to login..."
  fi
  echo -e "$(date +%F-%T.%6N) | 2FA token entered (length=${#ubic_2fa_token})." &>> "${eus_dir}/logs/unifi-login.log"
}

unifi_api_cookie_set() {
  local name="$1" value="$2" expiry="${3:-$(( $(date +%s) + 600 ))}"
  if [[ -f "${unifi_api_cookie}" ]]; then
    sed -i "/[[:space:]]${name}[[:space:]]/d" "${unifi_api_cookie}"
  fi
  printf "localhost\tFALSE\t/\tTRUE\t%s\t%s\t%s\n" "${expiry}" "${name}" "${value}" >> "${unifi_api_cookie}"
}

unifi_2fa_push_poll() {
  # $1 = the "data" JSON object from the MFA_AUTH_REQUIRED / Ubic2faTokenRequired response
  local mfa_json="$1"
  local mfa_cookie_full mfa_cookie_raw push_id max_wait_seconds=90 elapsed=0
  local poll_response self_response self_name skip_key
  local poll_pid poll_tmpfile loop_start poll_url poll_body
  if [[ "${unifi_core_system}" == 'true' ]]; then
    poll_url="https://localhost/api/auth/login/poll"
  else
    poll_url="${unifi_api_baseurl}/api/login"
  fi
  mfa_cookie_full=$(echo "${mfa_json}" | jq -r '.mfaCookie // empty')
  mfa_cookie_raw="${mfa_cookie_full#UBIC_2FA=}"
  push_id=$(echo "${mfa_json}" | jq -r '.authenticators[]? | select(.type=="push" and .status=="active") | .id' | head -n1)
  if [[ "${unifi_core_system}" == 'true' && ( -z "${mfa_cookie_full}" || -z "${push_id}" ) ]]; then
    echo -e "$(date +%F-%T.%6N) | No active push authenticator available in login response, falling back to manual 2FA token entry." &>> "${eus_dir}/logs/unifi-login.log"
    return 1
  fi
  if [[ "${unifi_core_system}" != 'true' && -z "${push_id}" ]]; then
    echo -e "$(date +%F-%T.%6N) | No active push authenticator available in login response, falling back to manual 2FA token entry." &>> "${eus_dir}/logs/unifi-login.log"
    return 1
  fi
  echo -e "$(date +%F-%T.%6N) | Push authenticator '${push_id}' found, attempting push-approval login (poll_url='${poll_url}')." &>> "${eus_dir}/logs/unifi-login.log"
  if [[ "${unifi_core_system}" == 'true' ]]; then
    unifi_api_cookie_set "UBIC_2FA" "${mfa_cookie_raw}"
  fi
  header
  echo -e "${GRAY_R}#${RESET} A push notification was sent to your device."
  echo -e "${GRAY_R}#${RESET} Approve it to continue, or press any key to enter a 6-digit code instead."
  echo -e "${GRAY_R}#${RESET} Waiting up to ${max_wait_seconds} seconds...\\n"
  poll_tmpfile=$(mktemp /tmp/EUS/push_poll_XXXXX)
  while (( elapsed < max_wait_seconds )); do
    loop_start=$(date +%s)
    if [[ "${unifi_core_system}" == 'true' ]]; then
      poll_body=$(jq -n --arg mfaCookie "${mfa_cookie_full}" '{mfaCookie: $mfaCookie, rememberMe: false}')
      echo "${poll_body}" | "${unifi_api_curl_cmd[@]}" --header "Content-Type: application/json" -d@- "${poll_url}" > "${poll_tmpfile}" &
    else
      "${unifi_api_curl_cmd[@]}" --data '{"poll_login":true,"remember":false,"strict":true}' "${poll_url}" > "${poll_tmpfile}" &
    fi
    poll_pid=$!
    while kill -0 "${poll_pid}" 2>/dev/null; do
      # shellcheck disable=SC2034
      if read -t 0.2 -n 1 -rs skip_key; then
        echo -e "$(date +%F-%T.%6N) | User pressed a key to skip push waiting after ~$(( elapsed + $(date +%s) - loop_start ))s, falling back to manual token entry." &>> "${eus_dir}/logs/unifi-login.log"
        kill "${poll_pid}" 2>/dev/null
        wait "${poll_pid}" 2>/dev/null
        rm -f "${poll_tmpfile}"
        return 1
      fi
    done
    wait "${poll_pid}" 2>/dev/null
    poll_response=$(cat "${poll_tmpfile}")
    (( elapsed += $(date +%s) - loop_start ))
    echo -e "$(date +%F-%T.%6N) | Push poll response (elapsed=${elapsed}s): $(redact_login_response <<< "${poll_response}")" &>> "${eus_dir}/logs/unifi-login.log"
    if [[ "${unifi_core_system}" == 'true' ]]; then
      self_name=$(echo "${poll_response}" | jq -r '.email // .sso_account // empty' 2>/dev/null)
      echo -e "$(date +%F-%T.%6N) | Post-poll check: self_name='$(log_username "${self_name}")'." &>> "${eus_dir}/logs/unifi-login.log"
    else
      self_response=$("${unifi_api_curl_cmd[@]}" "${unifi_api_baseurl}/api/self")
      self_name=$(echo "${self_response}" | jq -r '.data[0].name // .data[0].email // empty' 2>/dev/null)
      echo -e "$(date +%F-%T.%6N) | Post-poll /api/self check: self_name='$(log_username "${self_name}")'." &>> "${eus_dir}/logs/unifi-login.log"
    fi
    if [[ -n "${self_name}" ]]; then
      echo -e "$(date +%F-%T.%6N) | Push approval confirmed as '$(log_username "${self_name}")' after ~${elapsed}s." &>> "${eus_dir}/logs/unifi-login.log"
      if [[ -f "${unifi_api_cookie}" ]]; then
        sed -i '/[[:space:]]UBIC_2FA[[:space:]]/d' "${unifi_api_cookie}"
        echo -e "$(date +%F-%T.%6N) | Removed UBIC_2FA cookie from jar post-authentication." &>> "${eus_dir}/logs/unifi-login.log"
      fi
      local csrf_token
      csrf_token=$(awk -F'\t' '$6=="csrf_token" {print $7}' "${unifi_api_cookie}" | tail -n1)
      if [[ -n "${csrf_token}" ]]; then
        unifi_api_curl_cmd=(curl --tlsv1 --silent --cookie "${unifi_api_cookie}" --cookie-jar "${unifi_api_cookie}" --insecure --header "X-CSRF-Token: ${csrf_token}")
        echo -e "$(date +%F-%T.%6N) | Added X-CSRF-Token header (length=${#csrf_token}) to unifi_api_curl_cmd for post-push-login state-changing calls." &>> "${eus_dir}/logs/unifi-login.log"
      else
        echo -e "$(date +%F-%T.%6N) | WARNING: no csrf_token cookie found in jar after push approval; state-changing calls may still fail." &>> "${eus_dir}/logs/unifi-login.log"
      fi
      ( umask 077; echo "${poll_response}" > /tmp/EUS/application/login )
      chmod 600 /tmp/EUS/application/login 2>/dev/null
      rm -f "${poll_tmpfile}"
      return 0
    fi
  done
  rm -f "${poll_tmpfile}"
  echo -e "$(date +%F-%T.%6N) | Push approval timed out after ${max_wait_seconds}s, falling back to manual 2FA token entry." &>> "${eus_dir}/logs/unifi-login.log"
  header_red
  echo -e "${RED}#${RESET} No push approval received in time.\\n"
  sleep 2
  return 1
}

unifi_credentials() {
  username_text
  read -rp $' Username:\033[39m ' username
  if [[ -z "$username" ]]; then
    header_red
    echo -e "${GRAY_R}#${RESET} Username can't be blank...\\n\\n"
    sleep 3
    unset username
    username_text
    read -rp $' Username:\033[39m ' username
  fi
  echo -e "$(date +%F-%T.%6N) | Username entered: '$(log_username "${username}")'." &>> "${eus_dir}/logs/unifi-login.log"
  password_text
  read -srp " Password: " password
  if [[ -z "$password" ]]; then
    header_red
    echo -e "${GRAY_R}#${RESET} Password can't be blank...\\n\\n"
    sleep 3
    unset password
    password_text
    read -srp " Password: " password
  fi
  echo -e "$(date +%F-%T.%6N) | Password entered (length=${#password}, value not logged)." &>> "${eus_dir}/logs/unifi-login.log"
  header
  echo -e "${GRAY_R}#${RESET} Attempting to login..."
}

username_case_sensitive_check() {
  backup_username="${username}"
  local mongo_admin_dump admin_count match_found closest_hint
  mongo_admin_dump=$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('admin').find({})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g')
  admin_count=$(echo "${mongo_admin_dump}" | jq -r 'length' 2>/dev/null)
  username="$(echo "${mongo_admin_dump}" | jq -r '.[] | .name, .email' | grep -ix "\\b${backup_username}\\b")"
  if [[ -z "${username}" ]]; then
    match_found="false"
    if [[ ${#backup_username} -ge 3 ]]; then
      closest_hint=$(echo "${mongo_admin_dump}" | jq -r '.[] | .name, .email' | grep -i "^${backup_username:0:3}" | head -n1)
    else
      closest_hint=""
    fi
    if [[ -n "${closest_hint}" ]]; then
      echo -e "$(date +%F-%T.%6N) | username_case_sensitive_check: searched ${admin_count} admin accounts, match_found=${match_found}. A similarly-prefixed account exists (sanitized: '$(mask_partial "${closest_hint}")', length=${#closest_hint}), likely a typo of an existing account." &>> "${eus_dir}/logs/unifi-login.log"
    else
      echo -e "$(date +%F-%T.%6N) | username_case_sensitive_check: searched ${admin_count} admin accounts, match_found=${match_found}. No similarly-prefixed account found, likely an entirely wrong username, not a typo." &>> "${eus_dir}/logs/unifi-login.log"
    fi
    username="${backup_username}"
  else
    match_found="true"
    echo -e "$(date +%F-%T.%6N) | username_case_sensitive_check: searched ${admin_count} admin accounts, match_found=${match_found}." &>> "${eus_dir}/logs/unifi-login.log"
  fi
  unset backup_username
}

unifi_login() {
  if [[ "${executed_unifi_login}" != 'true' ]]; then
    username_case_sensitive_check
    if "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      echo -e "$(date +%F-%T.%6N) | unifi_login: unifi-core detected, using UniFi OS auth endpoint. two_factor='${two_factor}'." &>> "${eus_dir}/logs/unifi-login.log"
      if [[ "${two_factor}" == 'enabled' ]]; then
        ( umask 077; jq -n --arg username "$username" --arg password "$password" --arg ubic_2fa_token "$ubic_2fa_token" '{username: $username, password: $password, token: $ubic_2fa_token}' | "${unifi_api_curl_cmd[@]}" -d@- --header "Content-Type: application/json" "https://localhost/api/auth/login" &>> /tmp/EUS/application/login )
      else
        ( umask 077; jq -n --arg username "$username" --arg password "$password" '{username: $username, password: $password}' | "${unifi_api_curl_cmd[@]}" -d@- --header "Content-Type: application/json" "https://localhost/api/auth/login" &>> /tmp/EUS/application/login )
      fi
      chmod 600 /tmp/EUS/application/login 2>/dev/null
      echo -e "$(date +%F-%T.%6N) | UniFi OS login response: $(redact_login_response < /tmp/EUS/application/login)" &>> "${eus_dir}/logs/unifi-login.log"
      csrf_token=$(grep TOKEN "${unifi_api_cookie}" | awk '{print $7}' | awk -F'.' '{print $2}' | base64 -d 2>/dev/null | jq -r '.csrfToken // empty')
      if [[ -n "${csrf_token}" ]]; then
        echo -e "$(date +%F-%T.%6N) | CSRF token found (length=${#csrf_token}), rebuilding unifi_api_curl_cmd with X-CSRF-Token header." &>> "${eus_dir}/logs/unifi-login.log"
        unifi_api_curl_cmd=(curl --tlsv1 --silent --cookie "${unifi_api_cookie}" --cookie-jar "${unifi_api_cookie}" --insecure --header "X-CSRF-Token: ${csrf_token}")
      else
        echo -e "$(date +%F-%T.%6N) | WARNING: No CSRF token found in cookie jar after login attempt." &>> "${eus_dir}/logs/unifi-login.log"
      fi
    else
      echo -e "$(date +%F-%T.%6N) | unifi_login: standalone Network Application, using ${unifi_api_baseurl}/api/login. two_factor='${two_factor}'." &>> "${eus_dir}/logs/unifi-login.log"
      if [[ "${two_factor}" == 'enabled' ]]; then
        ( umask 077; jq -n --arg username "$username" --arg password "$password" --arg ubic_2fa_token "$ubic_2fa_token" '{username: $username, password: $password, ubic_2fa_token: $ubic_2fa_token}' | "${unifi_api_curl_cmd[@]}" -d@- "$unifi_api_baseurl/api/login" >> /tmp/EUS/application/login )
      else
        ( umask 077; jq -n --arg username "$username" --arg password "$password" '{username: $username, password: $password}' | "${unifi_api_curl_cmd[@]}" -d@- "$unifi_api_baseurl/api/login" >> /tmp/EUS/application/login )
      fi
      chmod 600 /tmp/EUS/application/login 2>/dev/null
      echo -e "$(date +%F-%T.%6N) | Network Application login response: $(redact_login_response < /tmp/EUS/application/login)" &>> "${eus_dir}/logs/unifi-login.log"
    fi
    unifi_login_check
    if [[ "${executed_unifi_login}" != 'true' ]]; then
      super_user_check
      executed_unifi_login="true"
      shred -u /tmp/EUS/application/login 2>/dev/null || rm -f /tmp/EUS/application/login 2>/dev/null
    fi
  fi
}

unifi_logout() {
  "${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/logout"
  echo -e "$(date +%F-%T.%6N) | unifi_logout called." &>> "${eus_dir}/logs/unifi-login.log"
  executed_unifi_login="false"
}

super_user_check() {
  if "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    jq --raw-output '.permissions["network.management"] | .[]' /tmp/EUS/application/login &> /tmp/EUS/accounts/network_permissions
    jq --raw-output '.isSuperAdmin' /tmp/EUS/application/login &> /tmp/EUS/accounts/super_admin
    #if grep -iq 'true' /tmp/EUS/accounts/super_admin; then user_is_super="true"; fi
    if grep -iq 'admin' /tmp/EUS/accounts/network_permissions; then user_is_admin="true"; fi
    if grep -iq 'readonly' /tmp/EUS/accounts/network_permissions; then user_is_readonly="true"; fi
    echo -e "$(date +%F-%T.%6N) | super_user_check (UOS): network_permissions=$(cat /tmp/EUS/accounts/network_permissions 2>/dev/null | tr '\n' ','), isSuperAdmin=$(cat /tmp/EUS/accounts/super_admin 2>/dev/null), user_is_admin='${user_is_admin}', user_is_readonly='${user_is_readonly}'." &>> "${eus_dir}/logs/unifi-login.log"
    if [[ "${user_is_readonly}" == 'true' && "${user_is_admin}" == 'true' ]]; then
      echo -e "$(date +%F-%T.%6N) | User '$(log_username "${username}")' rejected: both admin and readonly permissions present." &>> "${eus_dir}/logs/unifi-login.log"
      header_red
      echo -e "${GRAY_R}#${RESET} The user is an Administrator and Read Only user!"
      echo -e "${GRAY_R}#${RESET} Please remove the read only permission or login with administrator account! \\n\\n"
      while true; do
        read -rp $'\033[39m#\033[0m Would you like to try another account? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"")
              unifi_login_cleanup
              login_cleanup
              unifi_logout
              unifi_credentials
              unifi_login
              break;;
            [Nn]*) unifi_backup_cancel="true"; break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  else
    net_super_site_id="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('site').find({key:'super'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id[]')"
    if [[ -z "${net_super_site_id}" ]]; then net_super_site_id="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('site').find({key:'super'}).toArray()" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id')"; fi
    script_admin_id="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('admin').find({name:'${username}'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id[]' | head -n1)"
    if [[ -z "${script_admin_id}" ]]; then script_admin_id="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('admin').find({name:'${username}'}).toArray()" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id' | head -n1)"; fi
    if [[ -z "${script_admin_id}" ]]; then
      script_admin_id="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('admin').find({email:'${username}'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id[]' | head -n1)"
      if [[ -z "${script_admin_id}" ]]; then script_admin_id="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('admin').find({email:'${username}'}).toArray()" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id' | head -n1)"; fi
    fi
    local privilege_admin_ids
    privilege_admin_ids=$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('privilege').find({site_id:'${net_super_site_id}', role:'admin'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[].admin_id' | tr "\n" "|" | sed 's/|$//')
    echo -e "$(date +%F-%T.%6N) | super_user_check: net_super_site_id='${net_super_site_id}', script_admin_id='${script_admin_id}', privilege_admin_ids='${privilege_admin_ids}'." &>> "${eus_dir}/logs/unifi-login.log"
    if ! [[ "${script_admin_id}" =~ ^($privilege_admin_ids)$ ]]; then
      echo -e "$(date +%F-%T.%6N) | User '$(log_username "${username}")' (admin_id='${script_admin_id}') is NOT in the super-site admin privilege list." &>> "${eus_dir}/logs/unifi-login.log"
      header_red
      echo -e "${GRAY_R}#${RESET} Account/User ${GRAY_R}${username}${RESET} is not a Super Administrator.."
      echo -e "${GRAY_R}#${RESET} Please use the Super Administrator credentials! \\n\\n"
      while true; do
        read -rp $'\033[39m#\033[0m Would you like to try another account? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"")
              unifi_login_cleanup
              login_cleanup
              unifi_logout
              unifi_credentials
              unifi_login
              break;;
            [Nn]*) unifi_backup_cancel="true"; break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  fi
}

unifi_login_check() {
  net_admin="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('admin').find({name:'${username}'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id[]')"
  if [[ -z "${net_admin}" ]]; then net_admin="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('admin').find({name:'${username}'}).toArray()" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id')"; fi
  if [[ -z "${net_admin}" ]]; then
    net_admin="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('admin').find({email:'${username}'})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id[]')"
    if [[ -z "${net_admin}" ]]; then net_admin="$("${mongocommand}" --quiet --port 27117 ace --eval "db.getCollection('admin').find({email:'${username}'}).toArray()" | sed 's/\(ObjectId(\|)\|NumberLong(\)//g' | jq -r '.[]._id')"; fi
  fi
  echo -e "$(date +%F-%T.%6N) | unifi_login_check: username='$(log_username "${username}")', net_admin='${net_admin}', unifi_core_system='${unifi_core_system}'." &>> "${eus_dir}/logs/unifi-login.log"
  if [[ ( -z "${net_admin}" && "${unifi_core_system}" != 'true' ) ]]; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: account not found in admin collection by name or email for '$(log_username "${username}")'." &>> "${eus_dir}/logs/unifi-login.log"
    header_red
    echo -e "${GRAY_R}#${RESET} Account/User ${GRAY_R}${username}${RESET} does not exist in the database\\n\\n"
    while true; do
      read -rp $'\033[39m#\033[0m Would you like to try another account? (Y/n) ' yes_no
      case "$yes_no" in
          [Yy]*|"")
            unifi_login_cleanup
            login_cleanup
            unifi_credentials
            unifi_login
            break;;
          [Nn]*) 
            unifi_backup_cancel="true"
            unifi_login_cleanup
            break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  elif grep -iq "Ubic2faToken.*Required\\|2fa.*required\\|MFA token required\\|MFA_AUTH_REQUIRED" /tmp/EUS/application/login; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: 2FA required." &>> "${eus_dir}/logs/unifi-login.log"
    if [[ "${unifi_core_system}" == 'true' ]]; then
      mfa_json=$(jq -r '.data // empty' /tmp/EUS/application/login 2>/dev/null)
    else
      mfa_json=$(jq -r '.data[0] // empty' /tmp/EUS/application/login 2>/dev/null)
    fi
    unifi_login_cleanup
    header
    two_factor=enabled
    if [[ -n "${mfa_json}" ]] && unifi_2fa_push_poll "${mfa_json}"; then
      unifi_login_check
    else
      two_factor_request
      unifi_login
    fi
  elif grep -iq "Invalid2FAToken" /tmp/EUS/application/login; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: invalid 2FA token entered." &>> "${eus_dir}/logs/unifi-login.log"
    unifi_login_cleanup
    header_red
    echo -e "${GRAY_R}#${RESET} Login error... Invalid 2FA Token"
    two_factor=enabled
    two_factor_request
    unifi_login
  elif grep -iq "Invalid.*username.*password" /tmp/EUS/application/login; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: invalid username/password reported by API for '$(log_username "${username}")'." &>> "${eus_dir}/logs/unifi-login.log"
    unifi_login_cleanup
    header_red
    echo -e "${GRAY_R}#${RESET} Invalid username or password..."
    while true; do
      read -rp $'\033[39m#\033[0m Would you like to try again? (Y/n) ' yes_no
      case "$yes_no" in
          [Yy]*|"")
            unifi_login_cleanup
            unifi_credentials
            unifi_login
            break;;
          [Nn]*)
            unifi_backup_cancel="true"
            unifi_login_cleanup
            break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  elif grep -iq "error\\|Invalid.*username.*password" /tmp/EUS/application/login; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: generic error/credentials-incorrect for '${unifi_os_or_network}'." &>> "${eus_dir}/logs/unifi-login.log"
    header_red
    echo -e "${GRAY_R}#${RESET} ${unifi_os_or_network} credentials are incorrect, login failed.."
    while true; do
      read -rp $'\033[39m#\033[0m Would you like to try again? (Y/n) ' yes_no
      case "$yes_no" in
          [Yy]*|"")
            unifi_login_cleanup
            unifi_credentials
            unifi_login
            break;;
          [Nn]*)
            unifi_backup_cancel="true"
            unifi_login_cleanup
            break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  elif grep -iq "ok\\|id" /tmp/EUS/application/login; then
    echo -e "$(date +%F-%T.%6N) | BRANCH: login success for '$(log_username "${username}")'." &>> "${eus_dir}/logs/unifi-login.log"
    application_login="success"
    unifi_login_cleanup
    header
    echo -e "${GRAY_R}#${RESET} Login success! \\n"
    sleep 2
  else
    echo -e "$(date +%F-%T.%6N) | BRANCH: none matched, fell through all conditions unhandled. Raw response was: $(redact_login_response < /tmp/EUS/application/login 2>/dev/null)" &>> "${eus_dir}/logs/unifi-login.log"
  fi
}

login_cleanup() {
  echo -e "$(date +%F-%T.%6N) | login_cleanup: clearing username/password/2FA vars." &>> "${eus_dir}/logs/unifi-login.log"
  unset username
  unset password
  unset ubic_2fa_token
  unset user_name
  unset user_email
  unset user_name_exist
  unset user_email_exist
  unifi_login_cleanup
}

unifi_login_cleanup() {
  if [[ -f /tmp/EUS/application/login ]]; then
    echo -e "$(date +%F-%T.%6N) | unifi_login_cleanup: removing /tmp/EUS/application/login (already logged above)." &>> "${eus_dir}/logs/unifi-login.log"
  fi
  if ! "$(which dpkg)" -l unifi-core 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then rm --force /tmp/EUS/application/login 2> /dev/null; fi
  if [[ "${application_login}" != 'success' ]]; then rm --force /tmp/EUS/application/login 2> /dev/null; fi
}

application_login_attempt() {
  local attempt=0
  unifi_login
  while grep -q "error" /tmp/EUS/application/login &> /dev/null; do
    ((attempt++))
    echo -e "$(date +%F-%T.%6N) | application_login_attempt: retry #${attempt} after error in login response." &>> "${eus_dir}/logs/unifi-login.log"
    unifi_login
    unifi_login_cleanup
    application_startup_message
    sleep 5
  done;
  echo -e "$(date +%F-%T.%6N) | application_login_attempt: login loop exited after ${attempt} retries, application_login='${application_login}'." &>> "${eus_dir}/logs/unifi-login.log"
  unifi_logout
}

debug_check () {
  if [[ -z "${site}" ]]; then executed_unifi_list_sites="false"; unifi_list_sites; fi
  get_sysinfo
  if [[ -f /tmp/EUS/application/sysinfo ]]; then
    if grep -iq '"debug_mgmt":"warn"' /tmp/EUS/application/sysinfo || grep -iq '"debug_system":"warn"' /tmp/EUS/application/sysinfo; then
      header
      if [[ "${sysinfo_version}" -ge '511' ]]; then log_level_setting='Verbose'; else log_level_setting='More'; fi
      echo -e "${GRAY_R}#${RESET} Settings log level for management and system to ${log_level_setting}, this is required for the script to get the needed information."
      debug_warn_info="true"
      "${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"set-param\", \"key\":\"debug.mgmt\", \"value\":\"info\"}" "$unifi_api_baseurl/api/s/${site}/cmd/system" &>> /tmp/EUS/application/log_levels
      "${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"set-param\", \"key\":\"debug.system\", \"value\":\"info\"}" "$unifi_api_baseurl/api/s/${site}/cmd/system" &>> /tmp/EUS/application/log_levels
      sleep 3
      if ! grep "ok" /tmp/EUS/application/log_levels; then
        echo -e "${RED}#${RESET} Failed to set log level to ${log_level_setting}, please login to your UniFi Network Application and set the MGMT log level to ${log_level_setting}."
        echo -e "\\n${RED}#${RESET} UniFi Network Application Settings"
        echo -e "${RED}#${RESET} Settings > System > System Logging > Logging Levels"
        echo -e "\\n\\n${RED}#${RESET} Run the script again once you completed the step above."
        eus_exit 1
      fi
    fi
  fi
}

debug_check_no_upgrade() {
  if [[ "${debug_warn_info}" == 'true' ]]; then
    header
    echo -e "${GRAY_R}#${RESET} Setting log level for management and system back to normal.\\n\\n"
    sleep 3
    "${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"set-param\", \"key\":\"debug.mgmt\", \"value\":\"warn\"}" "$unifi_api_baseurl/api/s/${site}/cmd/system" &>> /tmp/EUS/application/log_levels
    "${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"set-param\", \"key\":\"debug.system\", \"value\":\"info\"}" "$unifi_api_baseurl/api/s/${site}/cmd/system" &>> /tmp/EUS/application/log_levels
    if ! grep -iq "ok" /tmp/EUS/application/log_levels; then
      echo -e "${RED}#${RESET} Failed to set log level back to normal."
    fi
  fi
}

alert_event_cleanup() {
  #alert_find_m=$("${mongocommand}" --port 27117 ace --eval 'db.alarm.find({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}})' | grep -c "log.* 127.0.0.1\|log.* 0:0:0:0:0:0:0:1")
  #event_find_m=$("${mongocommand}" --port 27117 ace --eval 'db.event.find({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}})' | grep -c "log.* 127.0.0.1\|log.* 0:0:0:0:0:0:0:1")
  if [[ "${application_login}" == 'success' ]]; then
    mongodb_server_version=$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')
    header
    echo -e "${GRAY_R}#${RESET} What would you like to do with the script login events?"
    echo -e "${GRAY_R}#${RESET} Deleting/Archiving can take a while on big setups.\\n"
    echo -e " [   ${WHITE_R}1${RESET}   ]  |  Delete the Events/Alerts ( default )"
    echo -e " [   ${WHITE_R}2${RESET}   ]  |  Archive the Alerts ( keeps the Alerts and deletes the Events )"
    echo -e " [   ${WHITE_R}3${RESET}   ]  |  Skip ( keep the Events/Alerts )\\n\\n\\n"
    read -rp $'Your choice | \033[39m' alert_event_cleanup_question
    case "$alert_event_cleanup_question" in
        1*|"")
          header
          echo -e "${GRAY_R}#${RESET} Deleting the Alerts/Events...\\n"
          sleep 2
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            # shellcheck disable=SC2154,SC2016
            deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alarm.deleteMany({'ip':{ '$regex': '127.0.0.1|0:0:0:0:0:0:0:1'}}) )" | jq '."deletedCount"')"
            echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} Alerts..."
            # shellcheck disable=SC2154,SC2016
            deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.event.deleteMany({'ip':{ '$regex': '127.0.0.1|0:0:0:0:0:0:0:1'}}) )" | jq '."deletedCount"')"
            echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} Events..."
          else
            # shellcheck disable=SC2154,SC2016
            "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.remove({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " Alerts" }' # nRemoved
            # shellcheck disable=SC2154,SC2016
            "${mongocommand}" --quiet --port 27117 ace --eval 'db.event.remove({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " Events" }' # nRemoved
          fi
          echo -e "\\n"
          sleep 2;;
        2*)
          header
          echo -e "${GRAY_R}#${RESET} Archiving the Alerts...\\n"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            # shellcheck disable=SC2016,SC2154
            modified_count="$("${mongocommand}" --quiet --port 27117 ace --eval ''"${mongoprefix}"'db.alarm.updateMany({"ip":{ "$regex": "127.0.0.1|0:0:0:0:0:0:0:1"}},{"$set": {"archived": true}}) )' | jq '."modifiedCount"')"
            echo -e "${GREEN}#${RESET} Successfully archived ${modified_count} Alerts..."
            # shellcheck disable=SC2154,SC2016
            deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.event.deleteMany({'ip':{ '$regex': '127.0.0.1|0:0:0:0:0:0:0:1'}}) )" | jq '."deletedCount"')"
            echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} Events..."
          else
            # shellcheck disable=SC2016,SC2154
            "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.update({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}},{$set: {"archived": true}},{multi: true})' | awk '{ nModified=$10 ; print "\033[1;32m#\033[0m Archived " nModified " Alerts" }' # nModified
            # shellcheck disable=SC2154,SC2016
            "${mongocommand}" --quiet --port 27117 ace --eval 'db.event.remove({"ip":{ $regex: "127.0.0.1|0:0:0:0:0:0:0:1"}},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " Alerts" }' # nRemoved
          fi
          echo -e "\\n"
          sleep 2;;
        3*) ;;
    esac
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                      UniFi Firmware Cache                                                                                       #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

declare -a device_models_list=()
declare -a special_devices_list=()
declare -a base_models_list=()
declare -a unifi_sites_list=()
declare -A site_desc_map=()
declare -A site_timezone_map=()
declare -A uap_mac_map=()
declare -A uap_mac_u6qca_map=()
declare -A usw_mac_map=()
declare -A usw_mac_gen2_map=()
declare -A ugw_mac_map=()
declare -A uxg_mac_map=()
declare -a uap_models_list=()
declare -a usw_models_list=()
declare -a ugw_models_list=()
declare -A custom_mac_map=()
declare -A schedule_mac_map=()
declare -A scheduled_mac_map=()
declare -A device_type_schedule_message=()

firmware_check_result=""
cached_fw_json=""
available_fw_json=""
cached_firmware_json=""

uap_upgrade_done="no"
usw_upgrade_done="no"
uxg_upgrade_done="no"
ugw_upgrade_done="no"
uap_upgrade_schedule_done="no"
usw_upgrade_schedule_done="no"
uxg_upgrade_schedule_done="no"
ugw_upgrade_schedule_done="no"

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                               Firmware Cache - check / model discovery / remove / download                                                                      #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

unifi_firmware_check() {
  if [[ -z "${site}" ]]; then unifi_get_site_variable; fi
  header
  echo -e "${GRAY_R}#${RESET} Checking for Firmware Updates..."
  echo -e "$(date +%F-%T.%6N) | Starting firmware update check via API (site: '${site}')." &>> "${eus_dir}/logs/firmware-cache.log"
  firmware_check_result="$("${unifi_api_curl_cmd[@]}" --data '{"cmd":"check-firmware-update"}' "$unifi_api_baseurl/api/s/${site}/cmd/system" 2>&1)"
  if echo "${firmware_check_result}" | grep -iq 'ok'; then
    echo -e "${GREEN}#${RESET} Successfully checked for firmware updates"
    echo -e "$(date +%F-%T.%6N) | Successfully checked for firmware updates (response contained 'ok')." &>> "${eus_dir}/logs/firmware-cache.log"
  else
    echo -e "${YELLOW}#${RESET} Firmware update check returned an unexpected response, please check the logs."
    echo -e "$(date +%F-%T.%6N) | WARNING | Firmware update check response did not contain 'ok'. Raw response: ${firmware_check_result}" &>> "${eus_dir}/logs/firmware-cache.log"
  fi
  firmware_check_result=""
  sleep 3
}

unifi_cache_models() {
  header
  echo -e "${GRAY_R}#${RESET} Catching all the device models on your UniFi Network Application.."
  echo -e "$(date +%F-%T.%6N) | Querying MongoDB for all adopted device models." &>> "${eus_dir}/logs/firmware-cache.log"
  local raw_models
  raw_models="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('device').find({})${mongosuffix}" | jq -r '.[].model' | awk '!a[$0]++')"
  if [[ -z "${raw_models}" ]]; then
    echo -e "${YELLOW}#${RESET} No adopted devices were found on your UniFi Network Application."
    echo -e "$(date +%F-%T.%6N) | WARNING | MongoDB query returned no device models, no adopted devices found." &>> "${eus_dir}/logs/firmware-cache.log"
    sleep 3
    return
  fi
  device_models_list=()
  special_devices_list=()
  while IFS= read -r model; do
    [[ -z "${model}" ]] && continue
    case "${model}" in
      UP1|UP6|USMINI)
        special_devices_list+=("${model}")
        echo -e "$(date +%F-%T.%6N) | Found special device model: ${model} (excluded from base models, remove-only)." &>> "${eus_dir}/logs/firmware-cache.log"
        ;;
      UDM)
        echo -e "$(date +%F-%T.%6N) | Skipping UDM, excluded from firmware cache workflow." &>> "${eus_dir}/logs/firmware-cache.log"
        ;;
      *)
        device_models_list+=("${model}")
        echo -e "$(date +%F-%T.%6N) | Found adoptable device model: ${model}." &>> "${eus_dir}/logs/firmware-cache.log"
        ;;
    esac
  done <<< "${raw_models}"
  if [[ "${#device_models_list[@]}" -gt 0 ]]; then
    echo -e "${GREEN}#${RESET} Successfully found all device models on your UniFi Network Application."
    echo -e "$(date +%F-%T.%6N) | Model discovery complete, ${#device_models_list[@]} standard model(s), ${#special_devices_list[@]} special model(s)." &>> "${eus_dir}/logs/firmware-cache.log"
  else
    echo -e "${YELLOW}#${RESET} No standard adoptable devices were found (only special or excluded models present)."
    echo -e "$(date +%F-%T.%6N) | WARNING | No standard device models after filtering. Special models: ${special_devices_list[*]:-none}." &>> "${eus_dir}/logs/firmware-cache.log"
  fi
  sleep 3
}

unifi_cache_remove() {
  if [[ "${#unifi_sites_list[@]}" -eq 0 ]]; then unifi_list_sites; fi
  unifi_get_site_variable
  header
  echo -e "$(date +%F-%T.%6N) | Starting cached firmware removal for site '${site}'." &>> "${eus_dir}/logs/firmware-cache.log"
  echo -e "$(date +%F-%T.%6N) | Fetching currently cached firmware list from API." &>> "${eus_dir}/logs/firmware-cache.log"
  cached_fw_json="$("${unifi_api_curl_cmd[@]}" --data '{"cmd":"list-cached"}' "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
  if [[ -z "${cached_fw_json}" ]] || ! echo "${cached_fw_json}" | jq -e '.data | length > 0' &>/dev/null; then
    echo -e "${YELLOW}#${RESET} No cached firmware found on the UniFi Network Application. \\n"
    echo -e "$(date +%F-%T.%6N) | WARNING | list-cached returned no entries, no cached firmware present." &>> "${eus_dir}/logs/firmware-cache.log"
    sleep 3
    return
  fi
  local platform_entries platform_count platform_device platform_version remove_result
  platform_entries="$(jq -r '
    [ .data[] | { path: (.path | split("/")[0]), device: .device, version: .version } ]
    | unique_by(.path)
    | .[]
    | .device + ":" + .version
  ' <<< "${cached_fw_json}")"
  platform_count="$(echo "${platform_entries}" | grep -c .)"
  echo -e "$(date +%F-%T.%6N) | list-cached response received (${#cached_fw_json} bytes). ${platform_count} unique base platform(s) to remove (grouped by path prefix)." &>> "${eus_dir}/logs/firmware-cache.log"
  local all_devices_logged
  all_devices_logged="$(jq -r '[.data[] | .device + "(" + (.path|split("/")[0]) + ")"] | join(", ")' <<< "${cached_fw_json}")"
  echo -e "$(date +%F-%T.%6N) | All cached device keys and their platform grouping: ${all_devices_logged}." &>> "${eus_dir}/logs/firmware-cache.log"
  while IFS= read -r entry; do
    [[ -z "${entry}" ]] && continue
    platform_device="${entry%%:*}"
    platform_version="${entry##*:}"
    echo -e "$(date +%F-%T.%6N) | Processing removal for platform '${platform_device}' version ${platform_version}." &>> "${eus_dir}/logs/firmware-cache.log"
    echo -ne "\\r${GRAY_R}#${RESET} Removing firmware version ${platform_version} for ${platform_device}..."
    remove_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"remove\", \"device\":\"${platform_device}\", \"version\":\"${platform_version}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
    if echo "${remove_result}" | grep -iq 'result.*true'; then
      echo -e "\\r${GREEN}#${RESET} Successfully removed cached firmware version ${platform_version} for ${platform_device}!"
      echo -e "$(date +%F-%T.%6N) | Successfully removed cached firmware version ${platform_version} for platform ${platform_device}." &>> "${eus_dir}/logs/firmware-cache.log"
    elif echo "${remove_result}" | grep -iq 'result.*false'; then
      echo -e "\\r${RED}#${RESET} Failed to remove cached firmware version ${platform_version} for ${platform_device}..."
      echo -e "$(date +%F-%T.%6N) | ERROR | Failed to remove cached firmware version ${platform_version} for platform ${platform_device}. API response: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
    else
      echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected API response removing ${platform_version} for platform ${platform_device}: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
    fi
  done <<< "${platform_entries}"
  echo -e "$(date +%F-%T.%6N) | Firmware removal pass complete." &>> "${eus_dir}/logs/firmware-cache.log"
  sleep 3
}

unifi_cache_download() {
  if [[ "${#unifi_sites_list[@]}" -eq 0 ]]; then unifi_list_sites; fi
  if [[ -z "${site}" ]]; then unifi_get_site_variable; fi
  echo -e "${GREEN}#${RESET} Downloading/Caching firmware versions for all device models on the UniFi Network Application..."
  echo -e "${GREEN}#${RESET} The duration of the download(s) depends on the internet connection.\\n\\n"
  echo -e "$(date +%F-%T.%6N) | Starting firmware download/cache pass for site '${site}'. Querying list-cached and list-available." &>> "${eus_dir}/logs/firmware-cache.log"
  cached_fw_json="$("${unifi_api_curl_cmd[@]}" --data '{"cmd":"list-cached"}' "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
  available_fw_json="$("${unifi_api_curl_cmd[@]}" --data '{"cmd":"list-available"}' "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
  echo -e "$(date +%F-%T.%6N) | list-cached: ${#cached_fw_json} bytes. list-available: ${#available_fw_json} bytes." &>> "${eus_dir}/logs/firmware-cache.log"
  echo -e "$(date +%F-%T.%6N) | Building base_models_list from ${#device_models_list[@]} device model(s)." &>> "${eus_dir}/logs/firmware-cache.log"
  local -A _base_seen=()
  local bm
  base_models_list=()
  for device_model in "${device_models_list[@]}"; do
    while IFS= read -r bm; do
      [[ -z "${bm}" || -n "${_base_seen[${bm}]}" ]] && continue
      _base_seen["${bm}"]=1
      base_models_list+=("${bm}")
      echo -e "$(date +%F-%T.%6N) | Added base model '${bm}' from available firmware (device model: ${device_model})." &>> "${eus_dir}/logs/firmware-cache.log"
    done < <(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .base_model' <<< "${available_fw_json}")
    while IFS= read -r bm; do
      [[ -z "${bm}" || -n "${_base_seen[${bm}]}" ]] && continue
      _base_seen["${bm}"]=1
      base_models_list+=("${bm}")
      echo -e "$(date +%F-%T.%6N) | Added base model '${bm}' from cached firmware path (device model: ${device_model})." &>> "${eus_dir}/logs/firmware-cache.log"
    done < <(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .path' <<< "${cached_fw_json}" | cut -d'/' -f1 | awk '!a[$0]++')
  done
  echo -e "$(date +%F-%T.%6N) | base_models_list has ${#base_models_list[@]} unique model(s): ${base_models_list[*]}" &>> "${eus_dir}/logs/firmware-cache.log"
  if [[ "${#base_models_list[@]}" -eq 0 ]]; then
    echo -e "${GREEN}#${RESET} All firmware versions are already up to date and cached, nothing to download."
    echo -e "$(date +%F-%T.%6N) | base_models_list is empty after querying available/cached, all firmware already current, or list-available returned no data." &>> "${eus_dir}/logs/firmware-cache.log"
    firmware_cached="yes"
    cached_firmware_json="${cached_fw_json}"
    return
  fi
  local fw_version cached_fw_version all_cached_versions older_cached_fws removed_cached_fw
  local remove_result download_result
  for device_model in "${base_models_list[@]}"; do
    echo -e "$(date +%F-%T.%6N) | Processing base model: ${device_model}." &>> "${eus_dir}/logs/firmware-cache.log"
    removed_cached_fw="false"
    fw_version="$(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .version' <<< "${available_fw_json}" | head -n1)"
    cached_fw_version="$(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .version' <<< "${cached_fw_json}" | head -n1)"
    echo -e "$(date +%F-%T.%6N) | ${device_model}, available: '${fw_version:-<none>}', cached: '${cached_fw_version:-<none>}'." &>> "${eus_dir}/logs/firmware-cache.log"
    all_cached_versions="$(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .version' <<< "${cached_fw_json}")"
    older_cached_fws="$(echo "${all_cached_versions}" | grep -v "^${cached_fw_version}$" || true)"
    if [[ -n "${older_cached_fws}" ]]; then
      echo -e "$(date +%F-%T.%6N) | ${device_model}, older cached versions found: $(echo "${older_cached_fws}" | tr '\n' ' ')." &>> "${eus_dir}/logs/firmware-cache.log"
    fi
    if ! jq -e --arg m "${device_model}" '.data[] | select(.device == $m)' <<< "${available_fw_json}" | grep -iq "${device_model}"; then
      if jq -e --arg m "${device_model}" '.data[] | select(.device == $m)' <<< "${cached_fw_json}" | grep -iq "${device_model}"; then
        echo -e "${YELLOW}#${RESET} Firmware version ${cached_fw_version} for ${device_model} is already cached!"
        echo -e "$(date +%F-%T.%6N) | ${device_model} not in available list but already cached at ${cached_fw_version}, nothing to do." &>> "${eus_dir}/logs/firmware-cache.log"
      else
        echo -e "$(date +%F-%T.%6N) | WARNING | ${device_model} not found in available or cached firmware, skipping." &>> "${eus_dir}/logs/firmware-cache.log"
      fi
    elif [[ "${cached_fw_version}" != "${fw_version}" && -n "${cached_fw_version}" ]]; then
      echo -ne "${GRAY_R}#${RESET} Removing cached firmware version ${cached_fw_version} for ${device_model}..."
      echo -e "$(date +%F-%T.%6N) | Cached version (${cached_fw_version}) differs from available (${fw_version}) for ${device_model}, removing." &>> "${eus_dir}/logs/firmware-cache.log"
      remove_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"remove\", \"device\":\"${device_model}\", \"version\":\"${cached_fw_version}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
      if echo "${remove_result}" | grep -iq 'result.*true'; then
        echo -e "\\r${GREEN}#${RESET} Successfully removed cached firmware version ${cached_fw_version} for ${device_model}!"
        echo -e "$(date +%F-%T.%6N) | Successfully removed stale cached version ${cached_fw_version} for ${device_model}." &>> "${eus_dir}/logs/firmware-cache.log"
        removed_cached_fw="true"
      elif echo "${remove_result}" | grep -iq 'result.*false'; then
        echo -e "\\r${RED}#${RESET} Failed to remove cached firmware version ${cached_fw_version} for ${device_model}..."
        echo -e "$(date +%F-%T.%6N) | ERROR | Failed to remove cached version ${cached_fw_version} for ${device_model}. API response: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
        cache_download_failed="yes"
      else
        echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response removing ${cached_fw_version} for ${device_model}: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
      fi
    fi
    if [[ -n "${older_cached_fws}" ]]; then
      local version
      while IFS= read -r version; do
        [[ -z "${version}" ]] && continue
        echo -ne "\\r${GRAY_R}#${RESET} Removing older cached firmware version ${version} for ${device_model}..."
        echo -e "$(date +%F-%T.%6N) | Removing older cached version ${version} for ${device_model}." &>> "${eus_dir}/logs/firmware-cache.log"
        remove_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"remove\", \"device\":\"${device_model}\", \"version\":\"${version}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
        if echo "${remove_result}" | grep -iq 'result.*true'; then
          echo -e "\\r${GREEN}#${RESET} Successfully removed older cached firmware version ${version} for ${device_model}!"
          echo -e "$(date +%F-%T.%6N) | Successfully removed older cached version ${version} for ${device_model}." &>> "${eus_dir}/logs/firmware-cache.log"
          removed_cached_fw="true"
        elif echo "${remove_result}" | grep -iq 'result.*false'; then
          echo -e "\\r${RED}#${RESET} Failed to remove cached firmware version ${version} for ${device_model}..."
          echo -e "$(date +%F-%T.%6N) | ERROR | Failed to remove older cached version ${version} for ${device_model}. API response: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
          cache_download_failed="yes"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response removing older version ${version} for ${device_model}: ${remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
        fi
      done <<< "${older_cached_fws}"
    fi
    if [[ "${removed_cached_fw}" == 'true' ]] || jq -e --arg m "${device_model}" '.data[] | select(.device == $m)' <<< "${available_fw_json}" | grep -iq "${device_model}"; then
      echo -ne "\\r${GRAY_R}#${RESET} Downloading firmware version ${fw_version} for ${device_model}..."
      echo -e "$(date +%F-%T.%6N) | Initiating download for ${device_model} version ${fw_version}." &>> "${eus_dir}/logs/firmware-cache.log"
      download_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"download\", \"device\":\"${device_model}\", \"version\":\"${fw_version}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
      if echo "${download_result}" | grep -iq 'result.*true'; then
        echo -e "\\r${GREEN}#${RESET} Successfully downloaded firmware version ${fw_version} for ${device_model}!"
        echo -e "$(date +%F-%T.%6N) | Successfully downloaded firmware version ${fw_version} for ${device_model}." &>> "${eus_dir}/logs/firmware-cache.log"
      elif echo "${download_result}" | grep -iq 'result.*false'; then
        echo -e "\\r${RED}#${RESET} Failed to download firmware version ${fw_version} for ${device_model}..."
        echo -e "$(date +%F-%T.%6N) | ERROR | Download failed for ${device_model} version ${fw_version}. API response: ${download_result}" &>> "${eus_dir}/logs/firmware-cache.log"
        cache_download_failed="yes"
      else
        echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected download response for ${device_model} version ${fw_version}: ${download_result}" &>> "${eus_dir}/logs/firmware-cache.log"
      fi
    fi
  done
  if [[ "${#special_devices_list[@]}" -gt 0 ]]; then
    echo -e "$(date +%F-%T.%6N) | Processing special device removal for ${#special_devices_list[@]} model(s): ${special_devices_list[*]}." &>> "${eus_dir}/logs/firmware-cache.log"
    local sp_cached_version sp_remove_result
    for device_model in "${special_devices_list[@]}"; do
      sp_cached_version="$(jq -r --arg m "${device_model}" '.data[] | select(.device == $m) | .version' <<< "${cached_fw_json}" | head -n1)"
      if [[ -n "${sp_cached_version}" ]]; then
        echo -ne "\\r${GRAY_R}#${RESET} Removing cached firmware version ${sp_cached_version} for ${device_model}..."
        echo -e "$(date +%F-%T.%6N) | Removing cached firmware for special device ${device_model} version ${sp_cached_version}." &>> "${eus_dir}/logs/firmware-cache.log"
        sp_remove_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"remove\", \"device\":\"${device_model}\", \"version\":\"${sp_cached_version}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
        if echo "${sp_remove_result}" | grep -iq 'result.*true'; then
          echo -e "\\r${GREEN}#${RESET} Successfully removed cached firmware version ${sp_cached_version} for ${device_model}!"
          echo -e "$(date +%F-%T.%6N) | Successfully removed cached firmware for ${device_model} version ${sp_cached_version}." &>> "${eus_dir}/logs/firmware-cache.log"
        elif echo "${sp_remove_result}" | grep -iq 'result.*false'; then
          echo -e "\\r${RED}#${RESET} Failed to remove cached firmware version ${sp_cached_version} for ${device_model}..."
          echo -e "$(date +%F-%T.%6N) | ERROR | Failed to remove cached firmware for ${device_model} version ${sp_cached_version}. API response: ${sp_remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response removing ${device_model} version ${sp_cached_version}: ${sp_remove_result}" &>> "${eus_dir}/logs/firmware-cache.log"
        fi
      else
        echo -e "$(date +%F-%T.%6N) | No cached firmware found for special device ${device_model}, nothing to remove." &>> "${eus_dir}/logs/firmware-cache.log"
      fi
    done
  fi
  special_devices_list=()
  sleep 3
  echo -e "$(date +%F-%T.%6N) | Refreshing post-download cached firmware list." &>> "${eus_dir}/logs/firmware-cache.log"
  cached_firmware_json="$("${unifi_api_curl_cmd[@]}" --data '{"cmd":"list-cached"}' "$unifi_api_baseurl/api/s/${site}/cmd/firmware" 2>&1)"
  echo -e "$(date +%F-%T.%6N) | Post-download cached firmware list received (${#cached_firmware_json} bytes)." &>> "${eus_dir}/logs/firmware-cache.log"
  if [[ "${cache_download_failed}" != 'yes' ]]; then
    firmware_cached="yes"
    echo -e "$(date +%F-%T.%6N) | Firmware cache pass completed successfully, firmware_cached=yes." &>> "${eus_dir}/logs/firmware-cache.log"
  else
    firmware_cached="no"
    echo -e "$(date +%F-%T.%6N) | ERROR | Firmware cache pass completed with failures, firmware_cached=no." &>> "${eus_dir}/logs/firmware-cache.log"
  fi
}

firmware_cache_question() {
  header
  echo -e "${GRAY_R}#${RESET} I highly recommand caching the firmware on the UniFi Network Application prior to the device upgrades."
  echo -e "$(date +%F-%T.%6N) | Prompting user for firmware cache confirmation." &>> "${eus_dir}/logs/firmware-cache.log"
  local yes_no firmware_cache_free_kb
  while true; do
    read -rp $'\033[39m#\033[0m Can we proceed with the firmware download/caching? (Y/n) ' yes_no
    case "$yes_no" in
        [Yy]*|"")
           echo -e "$(date +%F-%T.%6N) | User confirmed firmware caching (input: '${yes_no}')." &>> "${eus_dir}/logs/firmware-cache.log"
           unifi_cache_models
           if [[ "${#device_models_list[@]}" -eq 0 ]]; then
             echo -e "${YELLOW}#${RESET} Skipping firmware cache as there are no adopted devices. \\n"
             echo -e "$(date +%F-%T.%6N) | WARNING | Skipping firmware cache, device_models_list is empty after unifi_cache_models." &>> "${eus_dir}/logs/firmware-cache.log"
             sleep 3
             break
           fi
           unifi_firmware_check
           firmware_cache_free_kb="$(df -k /usr/lib/unifi/data/ | awk '{print $4}' | tail -n1)"
           echo -e "$(date +%F-%T.%6N) | Available disk space at /usr/lib/unifi/data/: ${firmware_cache_free_kb} KB." &>> "${eus_dir}/logs/firmware-cache.log"
           if [[ "${firmware_cache_free_kb}" -ge '1000000' ]]; then
             echo -e "$(date +%F-%T.%6N) | Sufficient disk space, proceeding with firmware cache download." &>> "${eus_dir}/logs/firmware-cache.log"
             unifi_cache_download
             firmware_cached="yes"
           else
             header_red
             echo -e "${RED}#${RESET} There is not enough disk space to download the firmware..\\n\\n"
             echo -e "$(date +%F-%T.%6N) | ERROR | Insufficient disk space, ${firmware_cache_free_kb} KB available, 1000000 KB required." &>> "${eus_dir}/logs/firmware-cache.log"
             sleep 3
           fi
           break;;
        [Nn]*)
           echo -e "$(date +%F-%T.%6N) | User declined firmware caching (input: '${yes_no}'), running firmware check only." &>> "${eus_dir}/logs/firmware-cache.log"
           unifi_firmware_check
           break;;
        *)
           echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"
           echo -e "$(date +%F-%T.%6N) | WARNING | Invalid user input '${yes_no}', reprompting." &>> "${eus_dir}/logs/firmware-cache.log"
           sleep 3;;
    esac
  done
}

firmware_cache_remove_question() {
  if [[ "${firmware_cached}" != 'yes' ]]; then
    echo -e "$(date +%F-%T.%6N) | firmware_cached is '${firmware_cached:-<unset>}', skipping cache remove/keep prompt." &>> "${eus_dir}/logs/firmware-cache.log"
    return
  fi
  local fw_dir_size firmware_choice yes_no
  fw_dir_size="$(du -sch /usr/lib/unifi/data/firmware | grep "total$" | awk '{print $1}')"
  echo -e "$(date +%F-%T.%6N) | firmware_cached=yes. Firmware directory size: ${fw_dir_size}. Evaluating post-upgrade cache disposition." &>> "${eus_dir}/logs/firmware-cache.log"
  header

  if [[ "${uap_upgrade_done}" == 'no' && "${uap_upgrade_schedule_done}" == 'no' && "${usw_upgrade_done}" == 'no' && "${usw_upgrade_schedule_done}" == 'no' && "${uxg_upgrade_done}" == 'no' && "${uxg_upgrade_schedule_done}" == 'no' && "${ugw_upgrade_done}" == 'no' && "${ugw_upgrade_schedule_done}" == 'no' ]]; then
    echo -e "$(date +%F-%T.%6N) | No devices were upgraded or scheduled, prompting user to keep or remove cached firmware." &>> "${eus_dir}/logs/firmware-cache.log"
    echo -e "${GRAY_R}#${RESET} There were 0 devices that required an upgrade, therefore we don't need the cached firmware anymore.."
    echo -e "${GRAY_R}#${RESET} Removing cached firmware will free up ${fw_dir_size} on your disk..\\n"
    echo -e "${GRAY_R}#${RESET} What would you like to do with the cached firmware?\\n\\n"
    echo -e " [   ${WHITE_R}1${RESET}   ]  |  Continue and keep the cached firmware. ( default )"
    echo -e " [   ${WHITE_R}2${RESET}   ]  |  Remove the cached firmware.\\n\\n"
    read -rp $'Your choice | \033[39m' firmware_choice
    case "$firmware_choice" in
        1|"") echo -e "$(date +%F-%T.%6N) | User chose to keep cached firmware (choice: '${firmware_choice:-default}')." &>> "${eus_dir}/logs/firmware-cache.log";;
        2) echo -e "$(date +%F-%T.%6N) | User chose to remove cached firmware (choice: 2)." &>> "${eus_dir}/logs/firmware-cache.log"; unifi_cache_remove;;
        *) echo -e "$(date +%F-%T.%6N) | Unrecognised choice '${firmware_choice}', keeping cached firmware by default." &>> "${eus_dir}/logs/firmware-cache.log";;
    esac

  elif [[ "${uap_upgrade_schedule_done}" == 'yes' || "${usw_upgrade_schedule_done}" == 'yes' || "${uxg_upgrade_schedule_done}" == 'yes' || "${ugw_upgrade_schedule_done}" == 'yes' ]]; then
    echo -e "$(date +%F-%T.%6N) | Upgrades were scheduled. Evaluating automatic cache removal scheduling (two_factor=${two_factor:-<unset>})." &>> "${eus_dir}/logs/firmware-cache.log"
    if [[ "${two_factor}" != 'enabled' ]]; then
      echo -e "${GRAY_R}#${RESET} Information: Your UniFi Network Application login credentials will be used/copied to that script."
      while true; do
        read -rp $'\033[39m#\033[0m Do you want to schedule a script to remove the cached firmware after the device upgrade schedule (24 hours/1 day later)? (Y/n) ' yes_no
        case "${yes_no}" in
            [Yy]*|"")
               echo -e "$(date +%F-%T.%6N) | User confirmed scheduling firmware cache removal (input: '${yes_no}')." &>> "${eus_dir}/logs/firmware-cache.log"
               local cron_day
               cron_day="$(date -d "+1 day" +"%a" | tr '[:upper:]' '[:lower:]')"
               mkdir -p /root/EUS/
               if [[ -f /root/EUS/remove_firmware_cache.sh && -s /root/EUS/remove_firmware_cache.sh && -f /etc/cron.d/eus_firmware_removal_script && -s /etc/cron.d/eus_firmware_removal_script ]]; then
                 header
                 local scheduled_time_hour scheduled_day
                 scheduled_time_hour="$(grep /root/EUS/remove_firmware_cache.sh /etc/cron.d/eus_firmware_removal_script | awk '{print $2}')"
                 scheduled_day="$(grep /root/EUS/remove_firmware_cache.sh /etc/cron.d/eus_firmware_removal_script | awk '{print $5}')"
                 if [[ "${scheduled_time_hour}" =~ ^[0-9]$ ]]; then scheduled_time_hour="0${scheduled_time_hour}"; fi
                 echo -e "${GRAY_R}#${RESET} The script already seems to be scheduled for: '${scheduled_day} ${scheduled_time_hour}:00'.."
                 echo -e "$(date +%F-%T.%6N) | Firmware removal cron already exists, scheduled ${scheduled_day} at ${scheduled_time_hour}:00. No changes made." &>> "${eus_dir}/logs/firmware-cache.log"
                 sleep 6
               else
                 if curl "${curl_argument[@]}" --output "/root/EUS/remove_firmware_cache.sh" 'https://get.glennr.nl/unifi/extra/remove_firmware_cache.sh'; then
                   echo -e "$(date +%F-%T.%6N) | Downloaded remove_firmware_cache.sh successfully." &>> "${eus_dir}/logs/firmware-cache.log"
                   sed -i "s/change_username/${username}/g" /root/EUS/remove_firmware_cache.sh
                   sed -i "s/change_password/${password}/g" /root/EUS/remove_firmware_cache.sh
                   chmod +x /root/EUS/remove_firmware_cache.sh
                   sed -i 's/\r//' /root/EUS/remove_firmware_cache.sh
                   tee /etc/cron.d/eus_firmware_removal_script &>/dev/null <<EOF
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
${cron_expr} * * ${cron_day} root /bin/bash /root/EUS/remove_firmware_cache.sh
EOF
                   echo -e "$(date +%F-%T.%6N) | Created cron entry '${cron_expr} * * ${cron_day}' for /root/EUS/remove_firmware_cache.sh." &>> "${eus_dir}/logs/firmware-cache.log"
                 else
                   echo -e "$(date +%F-%T.%6N) | ERROR | Failed to download remove_firmware_cache.sh, cron not created." &>> "${eus_dir}/logs/firmware-cache.log"
                 fi
               fi
               break;;
            [Nn]*) echo -e "$(date +%F-%T.%6N) | User declined scheduling firmware removal (input: '${yes_no}')." &>> "${eus_dir}/logs/firmware-cache.log"; break;;
            *)
              echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"
              echo -e "$(date +%F-%T.%6N) | WARNING | Invalid input '${yes_no}', reprompting." &>> "${eus_dir}/logs/firmware-cache.log"
              sleep 3;;
        esac
      done
    else
      echo -e "$(date +%F-%T.%6N) | Two-factor auth enabled, skipping firmware removal scheduling (credentials cannot be embedded)." &>> "${eus_dir}/logs/firmware-cache.log"
    fi
  else
    echo -e "$(date +%F-%T.%6N) | Upgrades in progress. Presenting cache disposition options (two_factor=${two_factor:-<unset>})." &>> "${eus_dir}/logs/firmware-cache.log"
    echo -e "${GRAY_R}#${RESET} Devices are currently using the cached firmware to upgrade... we have a few options."
    echo -e "${GRAY_R}#${RESET} Removing cached firmware will free up ${fw_dir_size} on your disk..\\n"
    if [[ "${two_factor}" != 'enabled' ]]; then
      echo -e " [   ${WHITE_R}1${RESET}   ]  |  Continue and keep the cached firmware. ( default )"
      echo -e " [   ${WHITE_R}2${RESET}   ]  |  Continue and schedule a script to remove the cached firmware after 1 hour."
      echo -e " [   ${WHITE_R}3${RESET}   ]  |  Wait 10 minutes, remove the cached firmware and then continue the script."
    else
      echo -e " [   ${WHITE_R}1${RESET}   ]  |  Continue and keep the cached firmware. ( default )"
      echo -e " [   ${WHITE_R}2${RESET}   ]  |  Wait 10 minutes, remove the cached firmware and then continue the script."
    fi
    echo -e "\\n"
    read -rp $'Your choice | \033[39m' firmware_choice
    echo -e "$(date +%F-%T.%6N) | User selected post-upgrade cache option: '${firmware_choice}' (two_factor=${two_factor:-<unset>})." &>> "${eus_dir}/logs/firmware-cache.log"
    if [[ "${two_factor}" != 'enabled' ]]; then
      case "$firmware_choice" in
          1|"") echo -e "$(date +%F-%T.%6N) | Keeping cached firmware (choice: '${firmware_choice:-default}')." &>> "${eus_dir}/logs/firmware-cache.log";;
          2)
            header
            echo -e "${GRAY_R}#${RESET} Your UniFi Network Application login credentials will be used/copied to that script."
            echo -e "${GRAY_R}#${RESET} The script will run after 1 hour and will be deleted/erased.\\n\\n"
            read -rp $'\033[39m#\033[0m Do you want to schedule the script? (y/N) ' yes_no
            case "$yes_no" in
                [Yy]*)
                   header
                   echo -e "${GRAY_R}#${RESET} Scheduling the script..\\n\\n" && sleep 2
                   mkdir -p /root/EUS/
                   echo -e "$(date +%F-%T.%6N) | User confirmed 1-hour scheduled removal (input: '${yes_no}'). Checking for existing cron." &>> "${eus_dir}/logs/firmware-cache.log"
                   if [[ -f /root/EUS/remove_firmware_cache.sh && -s /root/EUS/remove_firmware_cache.sh && -f /etc/cron.d/eus_firmware_removal_script && -s /etc/cron.d/eus_firmware_removal_script ]]; then
                     local scheduled_time_minute scheduled_time_hour
                     scheduled_time_minute="$(grep /root/EUS/remove_firmware_cache.sh /etc/cron.d/eus_firmware_removal_script | awk '{print $1}')"
                     scheduled_time_hour="$(grep /root/EUS/remove_firmware_cache.sh /etc/cron.d/eus_firmware_removal_script | awk '{print $2}')"
                     if [[ "${scheduled_time_hour}" =~ ^[0-9]$ ]]; then scheduled_time_hour="0${scheduled_time_hour}"; fi
                     if [[ "${scheduled_time_minute}" =~ ^[0-9]$ ]]; then scheduled_time_minute="0${scheduled_time_minute}"; fi
                     echo -e "${GRAY_R}#${RESET} The script seems to be scheduled already at '${scheduled_time_hour}:${scheduled_time_minute}'.."
                     echo -e "$(date +%F-%T.%6N) | Existing cron found, already scheduled at ${scheduled_time_hour}:${scheduled_time_minute}. No changes made." &>> "${eus_dir}/logs/firmware-cache.log"
                     sleep 6
                   else
                     if curl "${curl_argument[@]}" --output "/root/EUS/remove_firmware_cache.sh" 'https://get.glennr.nl/unifi/extra/remove_firmware_cache.sh'; then
                       echo -e "$(date +%F-%T.%6N) | Downloaded remove_firmware_cache.sh for 1-hour removal." &>> "${eus_dir}/logs/firmware-cache.log"
                       sed -i "s/change_username/${username}/g" /root/EUS/remove_firmware_cache.sh
                       sed -i "s/change_password/${password}/g" /root/EUS/remove_firmware_cache.sh
                       chmod +x /root/EUS/remove_firmware_cache.sh
                       sed -i 's/\r//' /root/EUS/remove_firmware_cache.sh
                       local time_minute time_hour cron_time_hour
                       time_minute="$(date '+%M' | sed 's/^0*//')"
                       time_hour="$(date '+%H' | sed 's/^0*//')"
                       cron_time_hour=$((time_hour + 1))
                       if [[ "${cron_time_hour}" == '24' ]]; then cron_time_hour=0; fi
                       if [[ -z "${time_minute}" ]]; then time_minute=0; fi
                       tee /etc/cron.d/eus_firmware_removal_script &>/dev/null <<EOF
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
${time_minute} ${cron_time_hour} * * * root /bin/bash /root/EUS/remove_firmware_cache.sh
EOF
                       echo -e "$(date +%F-%T.%6N) | Created 1-hour cron: minute=${time_minute}, hour=${cron_time_hour} for /root/EUS/remove_firmware_cache.sh." &>> "${eus_dir}/logs/firmware-cache.log"
                     else
                       echo -e "$(date +%F-%T.%6N) | ERROR | Failed to download remove_firmware_cache.sh, 1-hour cron not created." &>> "${eus_dir}/logs/firmware-cache.log"
                     fi
                   fi;;
                [Nn]*|"") echo -e "$(date +%F-%T.%6N) | User declined 1-hour removal scheduling (input: '${yes_no:-empty}')." &>> "${eus_dir}/logs/firmware-cache.log";;
            esac;;
          3)
            echo -e "$(date +%F-%T.%6N) | User chose to wait 10 minutes then remove cached firmware (choice: 3)." &>> "${eus_dir}/logs/firmware-cache.log"
            sleep 600
            unifi_cache_remove;;
          *) echo -e "$(date +%F-%T.%6N) | WARNING | Unrecognised choice '${firmware_choice}', keeping cached firmware by default." &>> "${eus_dir}/logs/firmware-cache.log";;
      esac
    else
      case "$firmware_choice" in
          1|"") echo -e "$(date +%F-%T.%6N) | Keeping cached firmware with 2FA enabled (choice: '${firmware_choice:-default}')." &>> "${eus_dir}/logs/firmware-cache.log";;
          2)
            echo -e "$(date +%F-%T.%6N) | User chose to wait 10 minutes then remove cached firmware with 2FA enabled (choice: 2)." &>> "${eus_dir}/logs/firmware-cache.log"
            sleep 600
            unifi_cache_remove;;
          *) echo -e "$(date +%F-%T.%6N) | WARNING | Unrecognised choice '${firmware_choice}' with 2FA enabled, keeping by default." &>> "${eus_dir}/logs/firmware-cache.log";;
      esac
    fi
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                      UniFi Devices Upgrade                                                                                      #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

unifi_get_site_variable() {
  if printf '%s\n' "${unifi_sites_list[@]}" | grep -iq "default"; then
    site='default'
  else
    site="${unifi_sites_list[0]}"
  fi
}

unifi_list_sites() {
  if [[ "${executed_unifi_list_sites}" == 'true' ]]; then
    return
  fi
  header
  echo -e "${GRAY_R}#${RESET} Catching all the site names! \\n\\n"
  local sites_json desc tz
  sites_json="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/self/sites" 2>&1)"
  unifi_sites_list=()
  while IFS= read -r site; do
    [[ -z "${site}" ]] && continue
    unifi_sites_list+=("${site}")
    desc="$(jq -r --arg s "${site}" '.data[] | select(.name == $s) | .desc' <<< "${sites_json}")"
    site_desc_map["${site}"]="${desc}"
    tz="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/sysinfo" | jq -r '.data[] | .timezone' | tail -n1)"
    site_timezone_map["${site}"]="${tz}"
    echo -e "${GREEN}#${RESET} Successfully found site with ID ${site}"
    echo -e "$(date +%F-%T.%6N) | Site found | id: '${site}' | description: '${desc}' | timezone: '${tz}'." &>> "${eus_dir}/logs/device-upgrade.log"
  done < <(jq -r '.data[] | .name' <<< "${sites_json}")

  echo -e "$(date +%F-%T.%6N) | Total sites discovered: ${#unifi_sites_list[@]}." &>> "${eus_dir}/logs/device-upgrade.log"
  sleep 2
  unifi_get_site_variable
  executed_unifi_list_sites="true"
}

get_site_desc() {
  site_desc="${site_desc_map[${site}]}"
}

uap_upgrading() {
  echo -e "\\n${GREEN}---${RESET}\\n"
  echo -e "${GRAY_R}#${RESET} The UniFi Access Points are currently ${unifi_upgrade_devices_var_1}..."
  echo -e "${GRAY_R}#${RESET} Waiting 20 seconds before updating the UniFi Switches."
  echo -e "\\n${GREEN}---${RESET}\\n"
  sleep 20
}

usw_upgrading() {
  echo -e "\\n${GREEN}---${RESET}\\n"
  echo -e "${GRAY_R}#${RESET} The UniFi Switches are currently ${unifi_upgrade_devices_var_1}..."
  echo -e "${GRAY_R}#${RESET} Waiting 20 seconds before updating the UniFi Gateways."
  echo -e "\\n${GREEN}---${RESET}\\n"
  sleep 20
}

cached_firmware_url() {
  if [[ "${firmware_cached}" != 'yes' ]]; then
    return
  fi
  cached_fw_path="$(jq -r --arg m "${model}" '.data[] | select(.device == $m) | .path' <<< "${cached_firmware_json}")"
  if [[ -z "${application_inform_address}" ]]; then
    local override_inform
    override_inform="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_mgmt'})${mongosuffix}" | jq -r '.[].override_inform_host')"
    if [[ "${override_inform}" == 'true' ]]; then
      application_inform_address="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('setting').find({key:'super_identity'})${mongosuffix}" | jq -r '.[].hostname')"
    else
      application_inform_address="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" | jq -r '.data[] | select(.uptime >= 0) | .inform_ip' | tail -n1)"
    fi
  fi
  if [[ -z "${http_unifi_port}" || -z "${cache_fw_port}" ]]; then
    if [[ -f "/usr/lib/unifi/data/system.properties" ]]; then
      http_unifi_port="$(grep "^unifi.http.port=" /usr/lib/unifi/data/system.properties | sed 's/unifi.http.port//g' | tr -d '="')"
    fi
    if [[ -z "${http_unifi_port}" ]]; then
      cache_fw_port="8080"
    else
      cache_fw_port="${http_unifi_port}"
    fi
  fi
}
uap_custom_upgrade_commands() {
  get_site_desc
  echo -e "$(date +%F-%T.%6N) | Sending custom upgrade to UAP '${uap_mac}' on site '${site_desc}' (url='${firmware_url}')." &>> "${eus_dir}/logs/device-upgrade.log"
  local uap_custom_result
  uap_custom_result="$("${unifi_api_curl_cmd[@]}" --data "{\"url\":\"${firmware_url}\", \"mac\":\"${uap_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade-external" 2>&1)"
  if echo "${uap_custom_result}" | grep -iq 'ok'; then
    echo -e "${GREEN}#${RESET} UAP with MAC address '${uap_mac}' from site '${site_desc}' is now upgrading.."
    echo -e "$(date +%F-%T.%6N) | Successfully started custom upgrade for UAP '${uap_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
  elif echo "${uap_custom_result}" | grep -iq 'UpgradeInProgress'; then
    echo -e "${YELLOW}#${RESET} UAP with MAC address '${uap_mac}' from site '${site_desc}' is already upgrading.."
    echo -e "$(date +%F-%T.%6N) | UAP '${uap_mac}' (site: '${site_desc}') was already upgrading when command was sent." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response for UAP '${uap_mac}' (site: '${site_desc}'): ${uap_custom_result}" &>> "${eus_dir}/logs/device-upgrade.log"
  fi
}

log_site_inventory() {
  local _site="${1}"
  local _stat_json="${2}"
  local _has_any=false
  while IFS= read -r _line; do
    [[ -z "${_line}" ]] && continue
    _has_any=true
    echo -e "$(date +%F-%T.%6N) | Site '${_site}' | ONLINE  | ${_line}" &>> "${eus_dir}/logs/device-upgrade.log"
  done < <(jq -r '.data[] | select(.type=="uap" or .type=="usw" or .type=="uxg" or .type=="ugw") | select(.uptime != null) | .type + " | " + .mac + " | model: " + .model + " | version: " + .version + " | upgrade_to: " + (.upgrade_to_firmware // "none") + " | upgradable: " + (.upgradable|tostring)' <<< "${_stat_json}")
  while IFS= read -r _line; do
    [[ -z "${_line}" ]] && continue
    _has_any=true
    echo -e "$(date +%F-%T.%6N) | Site '${_site}' | OFFLINE | ${_line}" &>> "${eus_dir}/logs/device-upgrade.log"
  done < <(jq -r '.data[] | select(.type=="uap" or .type=="usw" or .type=="uxg" or .type=="ugw") | select(.uptime == null) | select(.adopted == true) | .type + " | " + .mac + " | model: " + .model + " | version: " + .version + " | offline (adopted, skipped)"' <<< "${_stat_json}")
  if [[ "${_has_any}" == false ]]; then
    echo -e "$(date +%F-%T.%6N) | Site '${_site}' | no adopted devices found." &>> "${eus_dir}/logs/device-upgrade.log"
  fi
}

uap_upgrade() {
  echo -e "${GRAY_R}#${RESET} Checking UniFi Access Points for firmware ${unifi_upgrade_devices_var_2}..."
  local raw_uap_macs raw_uap_u6qca_macs stat_json uap_upgrade_result
  local legacy_uap_models model model_macs uap_count uap_mac
  for site in "${unifi_sites_list[@]}"; do
    stat_json="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" 2>&1)"
    if [[ "${option_upgrade}" == 'true' ]]; then
      raw_uap_macs="$(jq -r '.data[] | select((.type=="uap") and (.version>"3.8") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_uap_macs+=$'\n'"$(jq -r '.data[] | select((.type=="uap") and (.model=="UP1" or .model=="UP6") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    else
      raw_uap_macs="$(jq -r '.data[] | select((.type=="uap") and (.version>"3.8") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_uap_macs+=$'\n'"$(jq -r '.data[] | select((.type=="uap") and (.model=="UP1" or .model=="UP6") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    fi
    raw_uap_u6qca_macs="$(jq -r '.data[] | select((.type=="uap") and (.model=="UAP6MP" or .model=="U6M") and (.version<="5.66.0") and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    if [[ -n "${raw_uap_u6qca_macs}" ]]; then
      uap_mac_u6qca_map["${site}"]="${raw_uap_u6qca_macs}"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': U6QCA special MACs (U6-Pro/U6-Mesh on old fw): $(echo "${raw_uap_u6qca_macs}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
      while IFS= read -r uap_mac; do
        [[ -z "${uap_mac}" ]] && continue
        raw_uap_macs="$(echo "${raw_uap_macs}" | grep -v "^${uap_mac}$")"
      done <<< "${raw_uap_u6qca_macs}"
    fi
    raw_uap_macs="$(echo "${raw_uap_macs}" | awk 'NF && !a[$0]++')"
    if [[ -n "${raw_uap_macs}" ]]; then
      uap_mac_map["${site}"]="${raw_uap_macs}"
      uap_count="$(echo "${raw_uap_macs}" | wc -l)"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': ${uap_count} standard upgradable UAP MAC(s) found." &>> "${eus_dir}/logs/device-upgrade.log"
    fi
    if [[ -n "${uap_mac_map[${site}]}" ]]; then
      uap_upgrade_done="yes"
      if [[ "${uap_upgrade_message}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} ${unifi_upgrade_devices_var_1^} UniFi Access Points.\\n"; uap_upgrade_message="true"; fi
      get_site_desc
      while IFS= read -r uap_mac; do
        [[ -z "${uap_mac}" ]] && continue
        echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | Sending standard upgrade to UAP '${uap_mac}'." &>> "${eus_dir}/logs/device-upgrade.log"
        uap_upgrade_result="$("${unifi_api_curl_cmd[@]}" --data "{\"mac\":\"${uap_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade" 2>&1)"
        if echo "${uap_upgrade_result}" | grep -iq 'ok'; then
          echo -e "${GREEN}#${RESET} UAP with MAC address '${uap_mac}' from site '${site_desc}' is now ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | Successfully started upgrade for UAP '${uap_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
        elif echo "${uap_upgrade_result}" | grep -iq 'UpgradeInProgress'; then
          echo -e "${YELLOW}#${RESET} UAP with MAC address '${uap_mac}' from site '${site_desc}' is already ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | UAP '${uap_mac}' (site: '${site_desc}') was already upgrading." &>> "${eus_dir}/logs/device-upgrade.log"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected upgrade response for UAP '${uap_mac}' (site: '${site_desc}'): ${uap_upgrade_result}" &>> "${eus_dir}/logs/device-upgrade.log"
        fi
      done <<< "${uap_mac_map[${site}]}"
    fi
    legacy_uap_models="$(jq -r '.data[] | select((.type=="uap") and (.version<"3.8")) | .model' <<< "${stat_json}" | grep -v 'UP1' | awk '!a[$0]++')"
    if [[ -n "${legacy_uap_models}" ]]; then
      uap_custom="yes"
      uap_upgrade_done="yes"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy UAP models (version < 3.8): $(echo "${legacy_uap_models}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
      uap_models_list=()
      while IFS= read -r m; do [[ -n "${m}" ]] && uap_models_list+=("${m}"); done <<< "${legacy_uap_models}"
    fi
    if [[ "${uap_custom}" == 'yes' ]]; then
      for model in "${uap_models_list[@]}"; do
        model_macs="$(jq -r --arg m "${model}" '.data[] | select((.type=="uap") and (.version<"3.8") and (.model==$m) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
        custom_mac_map["${site}_${model}"]="${model_macs}"
        echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy UAP model '${model}' MACs: $(echo "${model_macs}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
        cached_firmware_url
        if [[ "${uap_custom_upgrade_message}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Custom upgrading UniFi Access Points! \\n"; uap_custom_upgrade_message="true"; fi
        if [[ "${firmware_cached}" == 'yes' ]]; then
          firmware_url="http://${application_inform_address}:${cache_fw_port}/dl/firmware-cached/${cached_fw_path}"
        elif [[ ${U7PG2[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~U7PG2&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/U7PG2/4.0.80.10875/BZ.qca956x.v4.0.80.10875.200111.2335.bin"
        elif [[ ${BZ2[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/BZ2/4.0.10.9653/BZ.ar7240.v4.0.10.9653.181205.1311.bin"
        elif [[ ${U2Sv2[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/U2Sv2/4.0.10.9653/BZ.qca9342.v4.0.10.9653.181205.1310.bin"
        elif [[ ${U2IW[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/U2IW/4.0.10.9653/BZ.qca933x.v4.0.10.9653.181205.1310.bin"
        elif [[ ${U7P[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/U7P/4.0.10.9653/BZ.ar934x.v4.0.10.9653.181205.1310.bin"
        elif [[ ${U2HSR[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/U2HSR/4.0.10.9653/BZ.ar7240.v4.0.10.9653.181205.1311.bin"
        elif [[ ${U7HD[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~U7HD&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/U7HD/4.0.80.10875/BZ.ipq806x.v4.0.80.10875.200111.1635.bin"
        elif [[ ${U7E[*]} =~ ${model} ]]; then
          firmware_url="http://dl.ui.com/unifi/firmware/U7E/3.8.17.6789/BZ.bcm4706.v3.8.17.6789.190110.0913.bin"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Model '${model}' does not match any known legacy UAP platform, skipping." &>> "${eus_dir}/logs/device-upgrade.log"
          continue
        fi
        echo -e "$(date +%F-%T.%6N) | Resolved firmware URL for model '${model}': '${firmware_url}'." &>> "${eus_dir}/logs/device-upgrade.log"
        while IFS= read -r uap_mac; do
          [[ -z "${uap_mac}" ]] && continue
          uap_custom_upgrade_commands
        done <<< "${custom_mac_map[${site}_${model}]}"
      done
    fi
    if [[ -n "${uap_mac_u6qca_map[${site}]}" ]]; then
      uap_upgrade_done="yes"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': starting U6QCA intermediate firmware upgrade." &>> "${eus_dir}/logs/device-upgrade.log"
      if [[ "${uap_custom_upgrade_message_u6qca}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Custom upgrading U6-Pro/U6-Mesh UniFi Access Points! \\n"; uap_custom_upgrade_message_u6qca="true"; fi
      firmware_url="https://dl.ui.com/unifi/firmware/UAP6MP/5.67.0.13114/BZ.ipq50xx_5.67.0+13114.210608.1558.bin"
      echo -e "$(date +%F-%T.%6N) | U6QCA intermediate firmware URL: '${firmware_url}'." &>> "${eus_dir}/logs/device-upgrade.log"
      while IFS= read -r uap_mac; do
        [[ -z "${uap_mac}" ]] && continue
        uap_custom_upgrade_commands
      done <<< "${uap_mac_u6qca_map[${site}]}"
    fi
  done
  echo -e "$(date +%F-%T.%6N) | UAP upgrade pass complete." &>> "${eus_dir}/logs/device-upgrade.log"
}

usw_custom_upgrade_commands() {
  get_site_desc
  echo -e "$(date +%F-%T.%6N) | Sending custom upgrade to USW '${usw_mac}' on site '${site_desc}' (url='${firmware_url}')." &>> "${eus_dir}/logs/device-upgrade.log"
  local usw_custom_result
  usw_custom_result="$("${unifi_api_curl_cmd[@]}" --data "{\"url\":\"${firmware_url}\", \"mac\":\"${usw_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade-external" 2>&1)"
  if echo "${usw_custom_result}" | grep -iq 'ok'; then
    echo -e "${GREEN}#${RESET} USW with MAC address '${usw_mac}' from site '${site_desc}' is now upgrading.."
    echo -e "$(date +%F-%T.%6N) | Successfully started custom upgrade for USW '${usw_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
  elif echo "${usw_custom_result}" | grep -iq 'UpgradeInProgress'; then
    echo -e "${YELLOW}#${RESET} USW with MAC address '${usw_mac}' from site '${site_desc}' is already upgrading.."
    echo -e "$(date +%F-%T.%6N) | USW '${usw_mac}' (site: '${site_desc}') was already upgrading when command was sent." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response for USW '${usw_mac}' (site: '${site_desc}'): ${usw_custom_result}" &>> "${eus_dir}/logs/device-upgrade.log"
  fi
}

usw_upgrade() {
  echo -e "${GRAY_R}#${RESET} Checking UniFi Switches for firmware ${unifi_upgrade_devices_var_2}..."
  local raw_usw_macs raw_usw_gen2_macs stat_json usw_upgrade_result
  local legacy_usw_models model model_macs usw_count usw_mac
  for site in "${unifi_sites_list[@]}"; do
    stat_json="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" 2>&1)"
    if [[ "${option_upgrade}" == 'true' ]]; then
      raw_usw_macs="$(jq -r '.data[] | select((.type=="usw") and (.version>"3.8") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_usw_macs+=$'\n'"$(jq -r '.data[] | select((.type=="usw") and (.model=="USMINI") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    else
      raw_usw_macs="$(jq -r '.data[] | select((.type=="usw") and (.version>"3.8") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_usw_macs+=$'\n'"$(jq -r '.data[] | select((.type=="usw") and (.model=="USMINI") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    fi
    raw_usw_gen2_macs="$(jq -r '.data[] | select((.type=="usw") and (.model=="USL16P" or .model=="USL24P") and (.version<="4.0.50") and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    if [[ -n "${raw_usw_gen2_macs}" ]]; then
      usw_mac_gen2_map["${site}"]="${raw_usw_gen2_macs}"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': Gen2 special MACs (USL16P/USL24P <= 4.0.50): $(echo "${raw_usw_gen2_macs}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
      while IFS= read -r usw_mac; do
        [[ -z "${usw_mac}" ]] && continue
        raw_usw_macs="$(echo "${raw_usw_macs}" | grep -v "^${usw_mac}$")"
        echo -e "$(date +%F-%T.%6N) | Site '${site}': excluded Gen2 MAC '${usw_mac}' from standard USW list." &>> "${eus_dir}/logs/device-upgrade.log"
      done <<< "${raw_usw_gen2_macs}"
    fi
    raw_usw_macs="$(echo "${raw_usw_macs}" | awk 'NF && !a[$0]++')"
    if [[ -n "${raw_usw_macs}" ]]; then
      usw_mac_map["${site}"]="${raw_usw_macs}"
      usw_count="$(echo "${raw_usw_macs}" | wc -l)"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': ${usw_count} standard upgradable USW MAC(s) found." &>> "${eus_dir}/logs/device-upgrade.log"
    fi
    if [[ -n "${usw_mac_map[${site}]}" ]]; then
      usw_upgrade_done="yes"
      if [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
      if [[ "${usw_upgrade_message}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} ${unifi_upgrade_devices_var_1^} UniFi Switches.\\n"; usw_upgrade_message="true"; fi
      get_site_desc
      while IFS= read -r usw_mac; do
        [[ -z "${usw_mac}" ]] && continue
        echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | Sending standard upgrade to USW '${usw_mac}'." &>> "${eus_dir}/logs/device-upgrade.log"
        usw_upgrade_result="$("${unifi_api_curl_cmd[@]}" --data "{\"mac\":\"${usw_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade" 2>&1)"
        if echo "${usw_upgrade_result}" | grep -iq 'ok'; then
          echo -e "${GREEN}#${RESET} USW with MAC address '${usw_mac}' from site '${site_desc}' is now ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | Successfully started upgrade for USW '${usw_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
        elif echo "${usw_upgrade_result}" | grep -iq 'UpgradeInProgress'; then
          echo -e "${YELLOW}#${RESET} USW with MAC address '${usw_mac}' from site '${site_desc}' is already ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | USW '${usw_mac}' (site: '${site_desc}') was already upgrading." &>> "${eus_dir}/logs/device-upgrade.log"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected upgrade response for USW '${usw_mac}' (site: '${site_desc}'): ${usw_upgrade_result}" &>> "${eus_dir}/logs/device-upgrade.log"
        fi
      done <<< "${usw_mac_map[${site}]}"
    fi
    legacy_usw_models="$(jq -r '.data[] | select((.type=="usw") and (.version<"3.8")) | .model' <<< "${stat_json}" | grep -v 'USMINI' | awk '!a[$0]++')"
    if [[ -n "${legacy_usw_models}" ]]; then
      usw_custom="yes"
      usw_upgrade_done="yes"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy USW models (version < 3.8): $(echo "${legacy_usw_models}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
      usw_models_list=()
      while IFS= read -r m; do [[ -n "${m}" ]] && usw_models_list+=("${m}"); done <<< "${legacy_usw_models}"
    fi
    if [[ "${usw_custom}" == 'yes' ]]; then
      for model in "${usw_models_list[@]}"; do
        model_macs="$(jq -r --arg m "${model}" '.data[] | select((.type=="usw") and (.version<"3.8") and (.model==$m) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
        custom_mac_map["${site}_${model}"]="${model_macs}"
        echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy USW model '${model}' MACs: $(echo "${model_macs}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
        cached_firmware_url
        if [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
        if [[ "${usw_custom_upgrade_message}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Custom ${unifi_upgrade_devices_var_1} UniFi Switches! \\n"; usw_custom_upgrade_message="true"; fi
        if [[ "${firmware_cached}" == 'yes' ]]; then
          firmware_url="http://${application_inform_address}:${cache_fw_port}/dl/firmware-cached/${cached_fw_path}"
        elif [[ ${USXG[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~USXG&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/USXG/4.0.80.10875/US.bcm5341x.v4.0.80.10875.200111.1635.bin"
        elif [[ ${US24P250[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~US24P250&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/US24P250/4.0.80.10875/US.bcm5334x.v4.0.80.10875.200111.2335.bin"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Model '${model}' does not match any known legacy USW platform, skipping." &>> "${eus_dir}/logs/device-upgrade.log"
          continue
        fi
        echo -e "$(date +%F-%T.%6N) | Resolved firmware URL for model '${model}': '${firmware_url}'." &>> "${eus_dir}/logs/device-upgrade.log"
        while IFS= read -r usw_mac; do
          [[ -z "${usw_mac}" ]] && continue
          usw_custom_upgrade_commands
        done <<< "${custom_mac_map[${site}_${model}]}"
      done
    fi
    if [[ -n "${usw_mac_gen2_map[${site}]}" ]]; then
      usw_upgrade_done="yes"
      if [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
      echo -e "$(date +%F-%T.%6N) | Site '${site}': starting Gen2 USW intermediate firmware upgrade." &>> "${eus_dir}/logs/device-upgrade.log"
      if [[ "${usw_custom_upgrade_message_gen2}" != "true" ]]; then echo -e "${GRAY_R}#${RESET} Custom upgrading Gen2 UniFi Switches! \\n"; usw_custom_upgrade_message_gen2="true"; fi
      firmware_url="https://dl.ui.com/unifi/firmware/USL16P/4.0.49.10569/US.rtl838x.v4.0.49.10569.190708.1559.bin"
      echo -e "$(date +%F-%T.%6N) | Gen2 USW intermediate firmware URL: '${firmware_url}'." &>> "${eus_dir}/logs/device-upgrade.log"
      while IFS= read -r usw_mac; do
        [[ -z "${usw_mac}" ]] && continue
        usw_custom_upgrade_commands
      done <<< "${usw_mac_gen2_map[${site}]}"
    fi
  done
  echo -e "$(date +%F-%T.%6N) | USW upgrade pass complete." &>> "${eus_dir}/logs/device-upgrade.log"
}

ugw_custom_upgrade_commands() {
  get_site_desc
  echo -e "$(date +%F-%T.%6N) | Sending custom upgrade to UGW '${ugw_mac}' on site '${site_desc}' (url='${firmware_url}')." &>> "${eus_dir}/logs/device-upgrade.log"
  local ugw_custom_result
  ugw_custom_result="$("${unifi_api_curl_cmd[@]}" --data "{\"url\":\"${firmware_url}\", \"mac\":\"${ugw_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade-external" 2>&1)"
  if echo "${ugw_custom_result}" | grep -iq 'ok'; then
    echo -e "${GREEN}#${RESET} UGW with MAC address '${ugw_mac}' from site '${site_desc}' is now upgrading.."
    echo -e "$(date +%F-%T.%6N) | Successfully started custom upgrade for UGW '${ugw_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
  elif echo "${ugw_custom_result}" | grep -iq 'UpgradeInProgress'; then
    echo -e "${YELLOW}#${RESET} UGW with MAC address '${ugw_mac}' from site '${site_desc}' is already upgrading.."
    echo -e "$(date +%F-%T.%6N) | UGW '${ugw_mac}' (site: '${site_desc}') was already upgrading when command was sent." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected response for UGW '${ugw_mac}' (site: '${site_desc}'): ${ugw_custom_result}" &>> "${eus_dir}/logs/device-upgrade.log"
  fi
}

ugw_upgrade() {
  echo -e "${GRAY_R}#${RESET} Checking UniFi Gateways and UniFi Security Gateways for firmware ${unifi_upgrade_devices_var_2}..."
  local raw_ugw_macs raw_uxg_macs stat_json uxg_upgrade_result ugw_upgrade_result
  local legacy_ugw_models model model_macs ugw_count uxg_count ugw_mac uxg_mac
  for site in "${unifi_sites_list[@]}"; do
    stat_json="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" 2>&1)"
    if [[ "${option_upgrade}" == 'true' ]]; then
      raw_uxg_macs="$(jq -r '.data[] | select((.type=="uxg") and (.version>"0.1.0") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_ugw_macs="$(jq -r '.data[] | select((.type=="ugw") and (.version>"4.4.20") and (.upgradable==true) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    else
      raw_uxg_macs="$(jq -r '.data[] | select((.type=="uxg") and (.version>"0.1.0") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
      raw_ugw_macs="$(jq -r '.data[] | select((.type=="ugw") and (.version>"4.4.20") and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
    fi
    raw_uxg_macs="$(echo "${raw_uxg_macs}" | awk 'NF && !a[$0]++')"
    raw_ugw_macs="$(echo "${raw_ugw_macs}" | awk 'NF && !a[$0]++')"
    if [[ -n "${raw_uxg_macs}" ]]; then
      uxg_mac_map["${site}"]="${raw_uxg_macs}"
      uxg_count="$(echo "${raw_uxg_macs}" | wc -l)"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': ${uxg_count} upgradable UXG MAC(s) found." &>> "${eus_dir}/logs/device-upgrade.log"
    fi
    if [[ -n "${raw_ugw_macs}" ]]; then
      ugw_mac_map["${site}"]="${raw_ugw_macs}"
      ugw_count="$(echo "${raw_ugw_macs}" | wc -l)"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': ${ugw_count} upgradable UGW MAC(s) found." &>> "${eus_dir}/logs/device-upgrade.log"
    fi
    if [[ -n "${uxg_mac_map[${site}]}" ]]; then
      uxg_upgrade_done="yes"
      if [[ "${check_usw_upgrade}" != 'yes' ]]; then check_usw_upgrades; elif [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
      get_site_desc
      while IFS= read -r uxg_mac; do
        [[ -z "${uxg_mac}" ]] && continue
        echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | Sending standard upgrade to UXG '${uxg_mac}'." &>> "${eus_dir}/logs/device-upgrade.log"
        uxg_upgrade_result="$("${unifi_api_curl_cmd[@]}" --data "{\"mac\":\"${uxg_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade" 2>&1)"
        if echo "${uxg_upgrade_result}" | grep -iq 'ok'; then
          echo -e "${GREEN}#${RESET} UXG with MAC address '${uxg_mac}' from site '${site_desc}' is now ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | Successfully started upgrade for UXG '${uxg_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
        elif echo "${uxg_upgrade_result}" | grep -iq 'UpgradeInProgress'; then
          echo -e "${YELLOW}#${RESET} UXG with MAC address '${uxg_mac}' from site '${site_desc}' is already ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | UXG '${uxg_mac}' (site: '${site_desc}') was already upgrading." &>> "${eus_dir}/logs/device-upgrade.log"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected upgrade response for UXG '${uxg_mac}' (site: '${site_desc}'): ${uxg_upgrade_result}" &>> "${eus_dir}/logs/device-upgrade.log"
        fi
      done <<< "${uxg_mac_map[${site}]}"
    fi
    if [[ -n "${ugw_mac_map[${site}]}" ]]; then
      ugw_upgrade_done="yes"
      if [[ "${check_usw_upgrade}" != 'yes' ]]; then check_usw_upgrades; elif [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
      get_site_desc
      while IFS= read -r ugw_mac; do
        [[ -z "${ugw_mac}" ]] && continue
        echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | Sending standard upgrade to UGW '${ugw_mac}'." &>> "${eus_dir}/logs/device-upgrade.log"
        ugw_upgrade_result="$("${unifi_api_curl_cmd[@]}" --data "{\"mac\":\"${ugw_mac}\"}" "$unifi_api_baseurl/api/s/${site}/cmd/devmgr/upgrade" 2>&1)"
        if echo "${ugw_upgrade_result}" | grep -iq 'ok'; then
          echo -e "${GREEN}#${RESET} UGW with MAC address '${ugw_mac}' from site '${site_desc}' is now ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | Successfully started upgrade for UGW '${ugw_mac}' (site: '${site_desc}')." &>> "${eus_dir}/logs/device-upgrade.log"
        elif echo "${ugw_upgrade_result}" | grep -iq 'UpgradeInProgress'; then
          echo -e "${YELLOW}#${RESET} UGW with MAC address '${ugw_mac}' from site '${site_desc}' is already ${unifi_upgrade_devices_var_1}.."
          echo -e "$(date +%F-%T.%6N) | UGW '${ugw_mac}' (site: '${site_desc}') was already upgrading." &>> "${eus_dir}/logs/device-upgrade.log"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Unexpected upgrade response for UGW '${ugw_mac}' (site: '${site_desc}'): ${ugw_upgrade_result}" &>> "${eus_dir}/logs/device-upgrade.log"
        fi
      done <<< "${ugw_mac_map[${site}]}"
    fi
    local legacy_ugw_models
    legacy_ugw_models="$(jq -r '.data[] | select((.type=="ugw") and (.version<"4.4.20")) | .model' <<< "${stat_json}" | awk '!a[$0]++')"
    if [[ -n "${legacy_ugw_models}" ]]; then
      ugw_custom="yes"
      ugw_upgrade_done="yes"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy UGW models (version < 4.4.20): $(echo "${legacy_ugw_models}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
      ugw_models_list=()
      while IFS= read -r m; do [[ -n "${m}" ]] && ugw_models_list+=("${m}"); done <<< "${legacy_ugw_models}"
    fi
    if [[ "${ugw_custom}" == 'yes' ]]; then
      for model in "${ugw_models_list[@]}"; do
        local model_macs
        model_macs="$(jq -r --arg m "${model}" '.data[] | select((.type=="ugw") and (.version<"4.4.20") and (.model==$m) and (.adopted==true) and (.uptime>=0)) | .mac' <<< "${stat_json}")"
        custom_mac_map["${site}_${model}"]="${model_macs}"
        echo -e "$(date +%F-%T.%6N) | Site '${site}': legacy UGW model '${model}' MACs: $(echo "${model_macs}" | tr '\n' ' ')." &>> "${eus_dir}/logs/device-upgrade.log"
        cached_firmware_url
        if [[ "${ugw_custom_upgrade_message}" != "true" ]]; then
          if [[ "${check_usw_upgrade}" != 'yes' ]]; then check_usw_upgrades; elif [[ "${check_uap_upgrade}" != 'yes' ]]; then check_uap_upgrades; fi
          echo -e "${GRAY_R}#${RESET} Custom upgrading UniFi Security Gateways! \n"
          ugw_custom_upgrade_message="true"
        fi
        if [[ "${firmware_cached}" == 'yes' ]]; then
          firmware_url="http://${application_inform_address}:${cache_fw_port}/dl/firmware-cached/${cached_fw_path}"
        elif [[ ${UGW3[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~UGW3&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/UGW3/4.4.51.5287926/UGW3.v4.4.51.5287926.tar"
        elif [[ ${UGW4[*]} =~ ${model} ]]; then
          firmware_url="$(curl -s "http://fw-update.ui.com/api/firmware-latest?filter=eq~~platform~~UGW4&filter=eq~~channel~~release" 2>/dev/null | jq -r '._embedded.firmware[]._links.data.href' 2>/dev/null | sed 's/https/http/g')"
          [[ -z "${firmware_url}" ]] && firmware_url="http://dl.ui.com/unifi/firmware/UGW4/4.4.51.5287926/UGW4.v4.4.51.5287926.tar"
        else
          echo -e "$(date +%F-%T.%6N) | WARNING | Model '${model}' does not match any known legacy UGW platform, skipping." &>> "${eus_dir}/logs/device-upgrade.log"
          continue
        fi
        echo -e "$(date +%F-%T.%6N) | Resolved firmware URL for model '${model}': '${firmware_url}'." &>> "${eus_dir}/logs/device-upgrade.log"
        while IFS= read -r ugw_mac; do
          [[ -z "${ugw_mac}" ]] && continue
          ugw_custom_upgrade_commands
        done <<< "${custom_mac_map[${site}_${model}]}"
      done
    fi
  done
  echo -e "$(date +%F-%T.%6N) | UXG/UGW upgrade pass complete." &>> "${eus_dir}/logs/device-upgrade.log"
}


check_uap_upgrades() {
  if [[ "${uap_upgrade_done}" == 'yes' ]]; then uap_upgrading; check_uap_upgrade="yes"; fi
}

check_usw_upgrades() {
  if [[ "${usw_upgrade_done}" == 'yes' ]]; then usw_upgrading; check_usw_upgrade="yes"; fi
}

check_uap_upgraded() {
  if [[ "${uap_upgrade_done}" == 'no' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Access Point(s) that needed a firmware ${unifi_upgrade_devices_var_2}."
    echo -e "$(date +%F-%T.%6N) | No UAPs required a firmware ${unifi_upgrade_devices_var_2}." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | UAP firmware ${unifi_upgrade_devices_var_2} started." &>> "${eus_dir}/logs/device-upgrade.log"
  fi
  echo ""
}

check_usw_upgraded() {
  if [[ "${usw_upgrade_done}" == 'no' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Switch(es) that needed a firmware ${unifi_upgrade_devices_var_2}."
    echo -e "$(date +%F-%T.%6N) | No USWs required a firmware ${unifi_upgrade_devices_var_2}." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | USW firmware ${unifi_upgrade_devices_var_2} started." &>> "${eus_dir}/logs/device-upgrade.log"
  fi
  echo ""
}

check_gw_upgraded() {
  if [[ "${uxg_upgrade_done}" == 'no' && "${ugw_upgrade_done}" == 'no' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Gateway(s) or UniFi Security Gateway(s) that needed a firmware ${unifi_upgrade_devices_var_2}."
    echo -e "$(date +%F-%T.%6N) | No UXG or UGW devices required a firmware ${unifi_upgrade_devices_var_2}." &>> "${eus_dir}/logs/device-upgrade.log"
  else
    echo -e "$(date +%F-%T.%6N) | UXG/UGW firmware ${unifi_upgrade_devices_var_2} started." &>> "${eus_dir}/logs/device-upgrade.log"
  fi
  echo ""
}

unifi_upgrade_devices() {
  header
  echo -e "\\n${GRAY_R}#${RESET} Starting the device ${unifi_upgrade_devices_var_2}!"
  echo -e "\\n${GREEN}---${RESET}\\n"
  echo -e "$(date +%F-%T.%6N) | ========== unifi_upgrade_devices START (${unifi_upgrade_devices_var_2}) ==========" &>> "${eus_dir}/logs/device-upgrade.log"
  local _inv_stat_json
  for site in "${unifi_sites_list[@]}"; do
    _inv_stat_json="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" 2>&1)"
    log_site_inventory "${site}" "${_inv_stat_json}"
  done
  uap_upgrade
  check_uap_upgraded
  usw_upgrade
  check_usw_upgraded
  ugw_upgrade
  check_gw_upgraded
  sleep 3
  echo -e "$(date +%F-%T.%6N) | ========== unifi_upgrade_devices END ==========" &>> "${eus_dir}/logs/device-upgrade.log"
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                 UniFi Devices Update Scheduling                                                                                 #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

check_uap_scheduled() {
  if [[ "${uap_upgrade_schedule_done}" == 'no' && "${uap_upgrade_schedule_done_message}" != 'yes' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Access Point(s) that needed a firmware ${unifi_upgrade_devices_var_2}, script didn't schedule any."
    echo -e "$(date +%F-%T.%6N) | No UAPs were eligible for scheduling." &>> "${eus_dir}/logs/device-schedule.log"
    uap_upgrade_schedule_done_message="yes"
  else
    echo -e "$(date +%F-%T.%6N) | UAP scheduling complete." &>> "${eus_dir}/logs/device-schedule.log"
  fi
}

check_usw_scheduled() {
  if [[ "${usw_upgrade_schedule_done}" == 'no' && "${usw_upgrade_schedule_done_message}" != 'yes' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Switch(es) that needed a firmware ${unifi_upgrade_devices_var_2}, script didn't schedule any."
    echo -e "$(date +%F-%T.%6N) | No USWs were eligible for scheduling." &>> "${eus_dir}/logs/device-schedule.log"
    usw_upgrade_schedule_done_message="yes"
  else
    echo -e "$(date +%F-%T.%6N) | USW scheduling complete." &>> "${eus_dir}/logs/device-schedule.log"
  fi
}

check_uxg_scheduled() {
  if [[ "${uxg_upgrade_schedule_done}" == 'no' && "${ugw_upgrade_schedule_done_message}" != 'yes' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Gateway(s) that needed a firmware ${unifi_upgrade_devices_var_2}, script didn't schedule any."
    echo -e "$(date +%F-%T.%6N) | No UXGs were eligible for scheduling." &>> "${eus_dir}/logs/device-schedule.log"
    ugw_upgrade_schedule_done_message="yes"
  else
    echo -e "$(date +%F-%T.%6N) | UXG scheduling complete." &>> "${eus_dir}/logs/device-schedule.log"
  fi
}

check_ugw_scheduled() {
  if [[ "${ugw_upgrade_schedule_done}" == 'no' && "${ugw_upgrade_schedule_done_message}" != 'yes' ]]; then
    echo -e "${GREEN}#${RESET} There were 0 UniFi Security Gateway(s) that needed a firmware ${unifi_upgrade_devices_var_2}, script didn't schedule any."
    echo -e "$(date +%F-%T.%6N) | No UGWs were eligible for scheduling." &>> "${eus_dir}/logs/device-schedule.log"
    ugw_upgrade_schedule_done_message="yes"
  else
    echo -e "$(date +%F-%T.%6N) | UGW scheduling complete." &>> "${eus_dir}/logs/device-schedule.log"
  fi
}

schedule_time_question() {
  header
  echo -e "${GRAY_R}#${RESET} Information: The device ${unifi_upgrade_devices_var_2} will be executed at the chosen time at the site's timezone."
  echo -e "${GRAY_R}#${RESET} At what time do you want to schedule your devices to update?"
  echo -e "\\n${GRAY_R}---${RESET}\\n"
  echo -e " [   ${WHITE_R}1 ${RESET}   ]  |  1 AM          ${GREEN}|${RESET}          [   ${WHITE_R}13${RESET}   ]  |  1 PM"
  echo -e " [   ${WHITE_R}2 ${RESET}   ]  |  2 AM          ${GREEN}|${RESET}          [   ${WHITE_R}14${RESET}   ]  |  2 PM"
  echo -e " [   ${WHITE_R}3 ${RESET}   ]  |  3 AM          ${GREEN}|${RESET}          [   ${WHITE_R}15${RESET}   ]  |  3 PM"
  echo -e " [   ${WHITE_R}4 ${RESET}   ]  |  4 AM          ${GREEN}|${RESET}          [   ${WHITE_R}16${RESET}   ]  |  4 PM"
  echo -e " [   ${WHITE_R}5 ${RESET}   ]  |  5 AM          ${GREEN}|${RESET}          [   ${WHITE_R}17${RESET}   ]  |  5 PM"
  echo -e " [   ${WHITE_R}6 ${RESET}   ]  |  6 AM          ${GREEN}|${RESET}          [   ${WHITE_R}18${RESET}   ]  |  6 PM"
  echo -e " [   ${WHITE_R}7 ${RESET}   ]  |  7 AM          ${GREEN}|${RESET}          [   ${WHITE_R}19${RESET}   ]  |  7 PM"
  echo -e " [   ${WHITE_R}8 ${RESET}   ]  |  8 AM          ${GREEN}|${RESET}          [   ${WHITE_R}20${RESET}   ]  |  8 PM"
  echo -e " [   ${WHITE_R}9 ${RESET}   ]  |  9 AM          ${GREEN}|${RESET}          [   ${WHITE_R}21${RESET}   ]  |  9 PM"
  echo -e " [   ${WHITE_R}10${RESET}   ]  |  10 AM         ${GREEN}|${RESET}          [   ${WHITE_R}22${RESET}   ]  |  10 PM"
  echo -e " [   ${WHITE_R}11${RESET}   ]  |  11 AM         ${GREEN}|${RESET}          [   ${WHITE_R}23${RESET}   ]  |  11 PM"
  echo -e " [   ${WHITE_R}12${RESET}   ]  |  12 PM         ${GREEN}|${RESET}          [   ${WHITE_R}24${RESET}   ]  |  12 AM"
  echo -e "\\n"
  local choice
  read -rp $'Your choice | \033[39m' choice
  case "$choice" in
     1)  cron_expr='0 1';  cron_expr_human='1 AM';;
     2)  cron_expr='0 2';  cron_expr_human='2 AM';;
     3)  cron_expr='0 3';  cron_expr_human='3 AM';;
     4)  cron_expr='0 4';  cron_expr_human='4 AM';;
     5)  cron_expr='0 5';  cron_expr_human='5 AM';;
     6)  cron_expr='0 6';  cron_expr_human='6 AM';;
     7)  cron_expr='0 7';  cron_expr_human='7 AM';;
     8)  cron_expr='0 8';  cron_expr_human='8 AM';;
     9)  cron_expr='0 9';  cron_expr_human='9 AM';;
     10) cron_expr='0 10'; cron_expr_human='10 AM';;
     11) cron_expr='0 11'; cron_expr_human='11 AM';;
     12) cron_expr='0 12'; cron_expr_human='12 PM';;
     13) cron_expr='0 13'; cron_expr_human='1 PM';;
     14) cron_expr='0 14'; cron_expr_human='2 PM';;
     15) cron_expr='0 15'; cron_expr_human='3 PM';;
     16) cron_expr='0 16'; cron_expr_human='4 PM';;
     17) cron_expr='0 17'; cron_expr_human='5 PM';;
     18) cron_expr='0 18'; cron_expr_human='6 PM';;
     19) cron_expr='0 19'; cron_expr_human='7 PM';;
     20) cron_expr='0 20'; cron_expr_human='8 PM';;
     21) cron_expr='0 21'; cron_expr_human='9 PM';;
     22) cron_expr='0 22'; cron_expr_human='10 PM';;
     23) cron_expr='0 23'; cron_expr_human='11 PM';;
     24) cron_expr='0 0';  cron_expr_human='12 AM';;
     *)
        header_red
        echo -e "${GRAY_R}#${RESET} '${choice}' is not a valid option..." && sleep 2
        echo -e "$(date +%F-%T.%6N) | WARNING | Invalid schedule time choice '${choice}', reprompting." &>> "${eus_dir}/logs/device-schedule.log"
        schedule_time_question;;
  esac
  echo -e "$(date +%F-%T.%6N) | User selected schedule time: ${cron_expr_human} (cron: '${cron_expr}')." &>> "${eus_dir}/logs/device-schedule.log"
}

device_upgrade_schedule() {
  local device_types=("uap" "usw" "uxg" "ugw")
  local device_type type_2 type_long site site_timezone eligible_macs eligible_count
  local scheduled_raw mac schedule_name schedule_result
  echo -e "$(date +%F-%T.%6N) | ========== device_upgrade_schedule START ==========" &>> "${eus_dir}/logs/device-schedule.log"
  for device_type in "${device_types[@]}"; do
    case "${device_type}" in
      uap) type_2="UAP"; type_long="UniFi Access Points";;
      usw) type_2="USW"; type_long="UniFi Switches";;
      uxg) type_2="UXG"; type_long="UniFi NeXt-Gen Gateways";;
      ugw) type_2="UGW"; type_long="UniFi Security Gateways";;
    esac
    echo -e "$(date +%F-%T.%6N) | Processing device type: ${type_2} (${type_long})." &>> "${eus_dir}/logs/device-schedule.log"
    for site in "${unifi_sites_list[@]}"; do
      get_site_desc
      site_timezone="${site_timezone_map[${site}]}"
      echo -e "$(date +%F-%T.%6N) | Site '${site}' (${site_desc}, tz: ${site_timezone}), fetching existing scheduled tasks." &>> "${eus_dir}/logs/device-schedule.log"
      scheduled_raw="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/rest/scheduletask" | jq -r '.data[] | select(.execute_only_once == true) | .upgrade_targets | .[] | .mac' 2>&1)"
      scheduled_mac_map["${site}"]="${scheduled_raw}"
      if [[ -n "${scheduled_raw}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Site '${site}': $(echo "${scheduled_raw}" | wc -l) already-scheduled MAC(s) found." &>> "${eus_dir}/logs/device-schedule.log"
      else
        echo -e "$(date +%F-%T.%6N) | Site '${site}': no existing scheduled tasks found." &>> "${eus_dir}/logs/device-schedule.log"
      fi
      if [[ "${option_upgrade}" == 'true' ]]; then
        eligible_macs="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" | jq -r --arg t "${device_type}" '.data[] | select((.type==$t) and (.upgradable==true) and (.adopted==true)) | .mac' 2>&1)"
      else
        eligible_macs="$("${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl/api/s/${site}/stat/device" | jq -r --arg t "${device_type}" '.data[] | select((.type==$t) and (.upgradable==true) and ((.version|split(".")[-1]|(tonumber? // 0))>(.upgrade_to_firmware|split(".")[-1]|(tonumber? // 0))) and (.adopted==true)) | .mac' 2>&1)"
      fi
      eligible_macs="$(echo "${eligible_macs}" | awk 'NF && !a[$0]++')"
      if [[ -z "${eligible_macs}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Site '${site}': no eligible ${type_2} MACs for scheduling." &>> "${eus_dir}/logs/device-schedule.log"
        continue
      fi
      eligible_count="$(echo "${eligible_macs}" | wc -l)"
      echo -e "$(date +%F-%T.%6N) | Site '${site}': ${eligible_count} eligible ${type_2} MAC(s) found." &>> "${eus_dir}/logs/device-schedule.log"
      schedule_mac_map["${site}_${device_type}"]="${eligible_macs}"
      case "${device_type}" in
        uap) uap_upgrade_schedule_done="yes";;
        usw) usw_upgrade_schedule_done="yes";;
        uxg) uxg_upgrade_schedule_done="yes";;
        ugw) ugw_upgrade_schedule_done="yes";;
      esac
      if [[ -z "${device_type_schedule_message[${device_type}]}" ]]; then
        echo -e "${GRAY_R}#${RESET} Scheduling updates for the ${type_long}.\\n"
        device_type_schedule_message["${device_type}"]="true"
      fi
      while IFS= read -r mac; do
        [[ -z "${mac}" ]] && continue
        if echo "${scheduled_mac_map[${site}]}" | grep -iq "^${mac}$"; then
          echo -e "${YELLOW}#${RESET} ${type_2} with MAC address '${mac}' from site '${site_desc}' is already scheduled.."
          echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | ${type_2} '${mac}' is already scheduled, skipping." &>> "${eus_dir}/logs/device-schedule.log"
        else
          schedule_name="EUS ${type_2} Upgrade | ${mac}"
          echo -e "$(date +%F-%T.%6N) | Site '${site_desc}' | Scheduling ${type_2} '${mac}' at ${cron_expr_human} (cron: '${cron_expr} * * *') tz '${site_timezone}'." &>> "${eus_dir}/logs/device-schedule.log"
          schedule_result="$("${unifi_api_curl_cmd[@]}" --data "{\"cron_expr\":\"${cron_expr} * * *\",\"name\":\"${schedule_name}\",\"execute_only_once\":true,\"action\":\"upgrade\",\"upgrade_targets\":[{\"mac\":\"${mac}\"}]}" "$unifi_api_baseurl/api/s/${site}/rest/scheduletask" 2>&1)"
          if echo "${schedule_result}" | grep -iq 'ok'; then
            echo -e "${GREEN}#${RESET} ${type_2} with MAC address '${mac}' from site '${site_desc}' is scheduled to ${unifi_upgrade_devices_var_2} at ${cron_expr_human} ${site_timezone}."
            echo -e "$(date +%F-%T.%6N) | Successfully scheduled ${type_2} '${mac}' (site: '${site_desc}') for ${unifi_upgrade_devices_var_2} at ${cron_expr_human} ${site_timezone}." &>> "${eus_dir}/logs/device-schedule.log"
          else
            echo -e "$(date +%F-%T.%6N) | ERROR | Failed to schedule ${type_2} '${mac}' (site: '${site_desc}'). API response: ${schedule_result}" &>> "${eus_dir}/logs/device-schedule.log"
          fi
        fi
      done <<< "${schedule_mac_map[${site}_${device_type}]}"
    done
    case "${device_type}" in
      uap) check_uap_scheduled;;
      usw) check_usw_scheduled;;
      uxg) check_uxg_scheduled;;
      ugw) check_ugw_scheduled;;
    esac
  done
  echo -e "$(date +%F-%T.%6N) | ========== device_upgrade_schedule END ==========" &>> "${eus_dir}/logs/device-schedule.log"
}

unifi_upgrade_scheduler() {
  schedule_time_question
  header
  echo -e "\\n${GRAY_R}#${RESET} Starting the device ${unifi_upgrade_devices_var_2} scheduler!"
  echo -e "\\n${GREEN}---${RESET}\\n"
  echo -e "$(date +%F-%T.%6N) | unifi_upgrade_scheduler started. cron_expr='${cron_expr}', cron_expr_human='${cron_expr_human}'." &>> "${eus_dir}/logs/device-schedule.log"
  device_upgrade_schedule
  sleep 3
  echo -e "$(date +%F-%T.%6N) | unifi_upgrade_scheduler complete." &>> "${eus_dir}/logs/device-schedule.log"
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                          UniFi Backup                                                                                           #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

unifi_backup () {
  backup_time=$(date +%Y%m%d_%H%M_%S%N)
  header
  echo -e "${GRAY_R}#${RESET} Creating the backup!"
  echo -e "${GRAY_R}#${RESET} This can take a while for big setups! \\n\\n"
  echo -e "$(date +%F-%T.%6N) | unifi_backup started. site='${site}', unifi='${unifi}', unifi_release='${unifi_release}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
  sleep 2
  auto_dir=$(grep ^autobackup.dir /var/lib/unifi/system.properties 2> /dev/null | sed 's/autobackup.dir=//g')
  echo -e "$(date +%F-%T.%6N) | auto_dir='${auto_dir}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
  if grep -q "^unifi:" /etc/group && grep -q "^unifi:" /etc/passwd; then
    if sudo -u unifi [ -w "${auto_dir}" ]; then touch /tmp/EUS/application/dir_writable; fi
    if [[ -f /tmp/EUS/application/dir_writable ]]; then
      unifi_write_permission="true"
      rm --force /tmp/EUS/application/dir_writable 2> /dev/null
    else
      unifi_write_permission="false"
    fi
  fi
  if ! [[ "${unifi}" =~ ^(5.6.0|5.6.1|5.6.2|5.6.3)$ || "${unifi_release::3}" -lt "56" ]]; then
    unifi_write_permission=pass
  fi
  echo -e "$(date +%F-%T.%6N) | unifi_write_permission='${unifi_write_permission}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
  # shellcheck disable=SC2012
  if [[ -n "$auto_dir" && "${unifi_write_permission}" =~ (true|pass) || $(ls -ld "${auto_dir}" 2> /dev/null | awk '{print $3":"$4}') == "unifi:unifi" ]]; then
    backup_location=custom
    if echo "${auto_dir}" | grep -q '/$'; then
      if ! [[ -d "${auto_dir}glennr-unifi-backups/" ]]; then mkdir "${auto_dir}glennr-unifi-backups/"; fi
      output="${auto_dir}glennr-unifi-backups/unifi_backup_${unifi}_${backup_time}.unf"
    else
      if ! [[ -d "${auto_dir}/glennr-unifi-backups/" ]]; then mkdir "${auto_dir}/glennr-unifi-backups/"; fi
      output="${auto_dir}/glennr-unifi-backups/unifi_backup_${unifi}_${backup_time}.unf"
    fi
  elif [[ -d /data/autobackup/ ]]; then
    if ! [[ -d /data/glennr-unifi-backups/ ]]; then mkdir /data/glennr-unifi-backups/; fi
    backup_location="sd_card"
    output="/data/glennr-unifi-backups/unifi_backup_${unifi}_${backup_time}.unf"
  elif [[ -d /sdcard/ ]] && [[ "${eus_dir}" == '/srv/EUS' ]]; then
    if ! [[ -d /sdcard/glennr-unifi-backups/ ]]; then mkdir /sdcard/glennr-unifi-backups/; fi
    backup_location="sd_card_unifi_os"
    output="/sdcard/glennr-unifi-backups/unifi_backup_${unifi}_${backup_time}.unf"
  else
    if ! [[ -d /usr/lib/unifi/data/backup/glennr-unifi-backups/ ]]; then mkdir /usr/lib/unifi/data/backup/glennr-unifi-backups/; fi
    backup_location="unifi_dir"
    output="/usr/lib/unifi/data/backup/glennr-unifi-backups/unifi_backup_${unifi}_${backup_time}.unf"
  fi
  echo -e "$(date +%F-%T.%6N) | backup_location='${backup_location}', output='${output}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
  local backup_endpoint backup_trigger_response
  if [[ "${unifi}" =~ ^(5.4.0|5.4.1)$ || "${unifi_release::3}" -lt "54" ]]; then
    backup_endpoint="$unifi_api_baseurl/api/s/${site}/cmd/system"
  else
    backup_endpoint="$unifi_api_baseurl/api/s/${site}/cmd/backup"
  fi
  echo -e "$(date +%F-%T.%6N) | Triggering backup via '${backup_endpoint}'..." &>> "${eus_dir}/logs/unifi-network-backup.log"
  backup_trigger_response=$("${unifi_api_curl_cmd[@]}" --data "{\"cmd\":\"backup\",\"days\":\"0\"}" "${backup_endpoint}")
  echo -e "$(date +%F-%T.%6N) | Backup trigger raw response: '${backup_trigger_response}'" &>> "${eus_dir}/logs/unifi-network-backup.log"
  path=$(echo "${backup_trigger_response}" | sed -n 's/.*\(\/dl.*unf\).*/\1/p')
  if [[ -z "${path}" ]]; then
    echo -e "$(date +%F-%T.%6N) | Could not extract a download path from the backup trigger response. Aborting download to avoid saving a bogus/empty backup file." &>> "${eus_dir}/logs/unifi-network-backup.log"
    return 1
  fi
  echo -e "$(date +%F-%T.%6N) | Downloading backup from '${unifi_api_baseurl}${path}' to '${output}'..." &>> "${eus_dir}/logs/unifi-network-backup.log"
  if "${unifi_api_curl_cmd[@]}" "$unifi_api_baseurl$path" -o "$output" --create-dirs &>> "${eus_dir}/logs/unifi-network-backup.log"; then
    echo -e "$(date +%F-%T.%6N) | Backup download curl command completed." &>> "${eus_dir}/logs/unifi-network-backup.log"
  else
    echo -e "$(date +%F-%T.%6N) | Backup download curl command failed (exit code $?)." &>> "${eus_dir}/logs/unifi-network-backup.log"
  fi
}

unifi_backup_check() {
  echo -e "$(date +%F-%T.%6N) | unifi_backup_check started. output='${output}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
  if [[ -f "${output}" && -s "${output}" ]]; then
    while true; do
      header
      echo -e "${GRAY_R}#${RESET} Checking if the backup got created!"
      echo -e "${GRAY_R}#${RESET} Backup Location: ${output}"
      for (( ; ; )); do
        stat_1=$(stat -c%s "${output}")
        sleep 10
        stat_2=$(stat -c%s "${output}")
        echo -e "$(date +%F-%T.%6N) | Size check: stat_1=${stat_1}, stat_2=${stat_2}." &>> "${eus_dir}/logs/unifi-network-backup.log"
        if [[ "${stat_1}" -eq "${stat_2}" ]]; then
          header
          echo -e "${GREEN}#${RESET} UniFi Network Application backup was successful!"
          echo -e "$(date +%F-%T.%6N) | Backup file size stable at ${stat_2} bytes, marking as success." &>> "${eus_dir}/logs/unifi-network-backup.log"
          sleep 2
          glennr_unifi_backup="success"
          break
        fi
        header_red
        echo -e "${RED}#${RESET} UniFi Network Application backup didn't finish yet!"
      done
      if [[ -f "${output}" && -s "${output}" ]]; then break; fi
    done
    if [[ "${glennr_unifi_backup}" == 'success' ]]; then
      echo -e "${GREEN}#${RESET} Changing backup file permissions to unifi:unifi!"
      echo -e "$(date +%F-%T.%6N) | Setting ownership to unifi:unifi for backup_location='${backup_location}'." &>> "${eus_dir}/logs/unifi-network-backup.log"
      if [[ "${backup_location}" == 'custom' ]]; then
        if ! [[ "${unifi}" =~ ^(5.6.0|5.6.1|5.6.2|5.6.3)$ || "${unifi_release::3}" -lt "56" ]]; then
          if echo "$auto_dir" | grep -q '/$'; then
            chown -R unifi:unifi "${auto_dir}glennr-unifi-backups/" &>> "${eus_dir}/logs/unifi-network-backup.log"
          else
            chown -R unifi:unifi "${auto_dir}/glennr-unifi-backups/" &>> "${eus_dir}/logs/unifi-network-backup.log"
          fi
        fi
      elif [[ "${backup_location}" == 'sd_card' ]]; then
        if ! [[ "${unifi}" =~ ^(5.6.0|5.6.1|5.6.2|5.6.3)$ || "${unifi_release::3}" -lt "56" ]]; then
          chown -R unifi:unifi /data/glennr-unifi-backups/ &>> "${eus_dir}/logs/unifi-network-backup.log"
        fi
      elif [[ "${backup_location}" == 'sd_card_unifi_os' ]]; then
        if ! [[ "${unifi}" =~ ^(5.6.0|5.6.1|5.6.2|5.6.3)$ || "${unifi_release::3}" -lt "56" ]]; then
          chown -R unifi:unifi /sdcard/glennr-unifi-backups/ &>> "${eus_dir}/logs/unifi-network-backup.log"
        fi
      elif [[ "${backup_location}" == 'unifi_dir' ]]; then
        if ! [[ "${unifi}" =~ ^(5.6.0|5.6.1|5.6.2|5.6.3)$ || "${unifi_release::3}" -lt "56" ]]; then
          chown -R unifi:unifi /usr/lib/unifi/data/backup/glennr-unifi-backups/ &>> "${eus_dir}/logs/unifi-network-backup.log"
        fi
      fi
      sleep 3
    fi
  else
    echo -e "$(date +%F-%T.%6N) | Backup file '${output}' missing or empty (likely due to failed trigger or download step logged above)." &>> "${eus_dir}/logs/unifi-network-backup.log"
    header_red
    echo -e "${RED}#${RESET} UniFi Network Application backup seems to have failed.."
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to try to perform another backup? (Y/n) ' yes_no
      case "${yes_no}" in
         [Yy]*|"")
            unifi_backup
            unifi_backup_check
            break;;
         [Nn]*)
            header
            echo -e "${GRAY_R}#${RESET} Skipping the UniFi Network Application backup.."; sleep 3
            echo -e "$(date +%F-%T.%6N) | User chose to skip the backup after a failed attempt." &>> "${eus_dir}/logs/unifi-network-backup.log"
            break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                     Ask For Device Upgrade                                                                                      #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

schedule_or_upgrade_now() {
  header
  echo -e "${GRAY_R}#${RESET} Please choice your device upgrade/downgrade option below."
  echo -e "\\n${GRAY_R}---${RESET}\\n"
  echo -e " [   ${WHITE_R}1${RESET}   ]  |  Upgrade all devices."
  echo -e " [   ${WHITE_R}2${RESET}   ]  |  Downgrade all devices."
  echo -e " [   ${WHITE_R}3${RESET}   ]  |  Schedule upgrades for all devices."
  echo -e " [   ${WHITE_R}4${RESET}   ]  |  Schedule downgrades for all devices."
  echo -e " [   ${WHITE_R}5${RESET}   ]  |  Cancel Script.\\n\\n"
  read -rp $'Your choice | \033[39m' choice
  case "$choice" in
     1)
        option_upgrade="true"
        unifi_upgrade_devices_var_1='upgrading'
        unifi_upgrade_devices_var_2='upgrade'
        unifi_upgrade_devices;;
     2)
        option_upgrade="false"
        unifi_upgrade_devices_var_1='downgrading'
        unifi_upgrade_devices_var_2='downgrade'
        unifi_upgrade_devices;;
     3)
        option_upgrade="true"
        unifi_upgrade_devices_var_1='upgrading'
        unifi_upgrade_devices_var_2='upgrade'
        unifi_upgrade_scheduler;;
     4)
        option_upgrade="false"
        unifi_upgrade_devices_var_1='downgrading'
        unifi_upgrade_devices_var_2='downgrade'
        unifi_upgrade_scheduler;;
     5) cancel_script;;
	 *) 
        header_red
        echo -e "${GRAY_R}#${RESET} '${choice}' is not a valid option..." && sleep 2
        schedule_or_upgrade_now;;
  esac
}

run_unifi_devices_upgrade() {
  if [[ "${executed_unifi_credentials}" != 'true' ]]; then
    unifi_credentials
    executed_unifi_credentials="true"
  fi
  unifi_login
  unifi_list_sites
  override_inform_host
  firmware_cache_question
  schedule_or_upgrade_now
  firmware_cache_remove_question
}

only_run_unifi_devices_upgrade() {
  unifi_credentials
  unifi_login
  unifi_list_sites
  override_inform_host
  firmware_cache_question
  schedule_or_upgrade_now
  firmware_cache_remove_question
  unifi_logout
  alert_event_cleanup
  devices_update_finish
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                   5.10.x Upgrades ( 5.6.42 )                                                                                    #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

unifi_firmware_requirement() {
  eus_directory_location="/tmp/EUS"
  eus_create_directories "requirement"
  header
  echo -e "${GRAY_R}#${RESET} Checking if all devices pass the minimum required firmware check..." # Gen1 Switches, Gen1/Gen2/Gen3 Access Points and all USG models.
  "${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('device').find({model: {\$in: ['UGWXG', 'UGW4', 'UGW3', 'US48P750', 'S248750', 'US48P500', 'S248500', 'US48', 'US48PL2', 'US24P500', 'S224500', 'US24P250', 'S224250', 'US24', 'US24PL2', 'US16P150', 'S216150', 'USXG', 'US8P150', 'S28150', 'US8P60', 'US8', 'USC8', 'USC8P450', 'US6XG150', 'U7HD', 'U7SHD', 'UCXG', 'UXSDM', 'UXBSDM', 'U7PG2', 'U7LT', 'U7LR', 'U7IW', 'U7MSH', 'U7MP', 'U7EDU', 'U7IWP', 'BZ2', 'BZ2LR', 'U2Sv2', 'U2SV2', 'U2Lv2', 'U2LV2', 'U2O', 'U5O', 'U2HSR', 'U2IW', 'U7P', 'U7E', 'U7Ev2', 'U7EV2', 'U7O']}})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)\|ISODate(//g' | jq '.[] | {type: .type, model: .model, version: .version, build_id: (.version | split(".") | .[3]), connected_at: .connected_at}' > /tmp/EUS/requirement/device_type_model_version
  sed -i 's/"connected_at": null/"connected_at": 0/g' /tmp/EUS/requirement/device_type_model_version
  while read -r build_id; do
    if [[ "${required_upgrade}" == 'true' ]]; then break; fi
    if [[ "${build_id}" -lt "9636" ]]; then required_upgrade="true"; fi
  done < <(jq -r '. | select((.type == "uap" or .type == "usw") and (.connected_at > 0)) | .build_id' /tmp/EUS/requirement/device_type_model_version | awk '!NF || !seen[$0]++')
  while read -r build_id; do
    if [[ "${required_upgrade}" == 'true' ]]; then break; fi
    if [[ "${build_id}" -lt "12088" ]]; then required_upgrade="true"; fi
  done < <(jq -r '. | select((.type == "uap" or .type == "usw")) | select(.model|test("^UA","^US6")) | select(.connected_at > 0) | .build_id' /tmp/EUS/requirement/device_type_model_version | awk '!NF || !seen[$0]++')
  while read -r build_id; do
    if [[ "${required_upgrade}" == 'true' ]]; then break; fi
    if [[ "${build_id}" -lt "5140624" ]]; then required_upgrade="true"; fi
  done < <(jq -r '. | select((.type == "ugw") and (.connected_at > 0)) | .build_id' /tmp/EUS/requirement/device_type_model_version | awk '!NF || !seen[$0]++')
  if [[ "${required_upgrade}" == 'true' ]]; then
    echo -e "${YELLOW}#${RESET} There are devices that require to be updated in order to manage them..."
  else
    echo -e "${GREEN}#${RESET} None of the devices need to be upgraded! You're all good!"
  fi
  sleep 3
  if [[ "${required_upgrade}" == 'true' && "${executed_unifi_credentials}" != 'true' ]]; then
    executed_unifi_credentials="true"
    header
    echo -e "${GRAY_R}#${RESET} Your devices need a firmware upgrade in order to continue to manage them."
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to use the script to upgrade all your devices? (Y/n) ' yes_no
      case "$yes_no" in
          [Yy]*|"")
             unifi_credentials
             unifi_login
             break;;
          [Nn]*)
             echo -e "\\n${RED}---${RESET}\\n"
             echo -e "${GRAY_R}#${RESET} Taking the risk of not upgrading your devices..."
             run_unifi_firmware_check="no"
             break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  fi
  if [[ "${required_upgrade}" == 'true' && "${run_unifi_firmware_check}" != 'no' ]]; then
    while true; do
      header
      echo -e "${GRAY_R}#${RESET} Your devices need to be updated in order to work with the newer UniFi Network Application releease..."
      echo -e "${GRAY_R}#${RESET} What would you like to do? \\n"
      echo -e " [   ${WHITE_R}1${RESET}   ]  |  Update all devices via the script ( default )"
      echo -e " [   ${WHITE_R}2${RESET}   ]  |  Don't upgrade the devices"
      echo -e " [   ${WHITE_R}3${RESET}   ]  |  cancel\\n\\n\\n"
      read -rp $'Your choice | \033[39m' required_upgrade_question
      case "$required_upgrade_question" in
          1*|"") run_unifi_devices_upgrade; break;;
          2*) break;;
          3*) cancel_script; break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer with 1, 2 or 3...\\n"; sleep 3;;
      esac
    done
  fi
}

usg_unsupported_notice() {
  eus_directory_location="/tmp/EUS"
  eus_create_directories "requirement"
  header
  echo -e "${GRAY_R}#${RESET} Checking if your setup contains any UniFi Security Gateway models..."
  "${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('device').find({model: {\$in: ['UGWXG', 'UGW4', 'UGW3']}})${mongosuffix}" | sed 's/\(ObjectId(\|)\|NumberLong(\)\|ISODate(//g' | jq 'map(select(.type != null) | {type: .type, model: .model, version: .version, build_id: (.version | split(".") | .[3] // "unknown"), connected_at: .connected_at, site_id: .site_id, mac: .mac})' > /tmp/EUS/requirement/usg_unsupported_notice
  sed -i 's/"connected_at": null/"connected_at": 0/g' /tmp/EUS/requirement/usg_unsupported_notice
  usg_unsupported_site_count="$(jq 'length' /tmp/EUS/requirement/usg_unsupported_notice 2> /dev/null)"
  if [[ "${usg_unsupported_site_count}" -gt "5" ]]; then usg_unsupported_site_count_max="8"; else usg_unsupported_site_count_max="${usg_unsupported_site_count}"; fi
  if [[ "${usg_unsupported_site_count}" -ge "1" ]]; then
    usg_unsupported_site_number="0"
    sed -i 's/UGW3/USG3/g' /tmp/EUS/requirement/usg_unsupported_notice
    sed -i 's/UGW4/USG-Pro-4/g' /tmp/EUS/requirement/usg_unsupported_notice
    sed -i 's/UGWXG/USG-XG-8/g' /tmp/EUS/requirement/usg_unsupported_notice
    until [[ "${usg_unsupported_site_number}" == "${usg_unsupported_site_count_max}" ]]; do
      usg_unsupported_model="$(jq -r ".[${usg_unsupported_site_number}].model" /tmp/EUS/requirement/usg_unsupported_notice 2> /dev/null)"
      usg_unsupported_mac="$(jq -r ".[${usg_unsupported_site_number}].mac" /tmp/EUS/requirement/usg_unsupported_notice 2> /dev/null)"
      usg_unsupported_site_object_id="$(jq -r ".[${usg_unsupported_site_number}].site_id" /tmp/EUS/requirement/usg_unsupported_notice 2> /dev/null)"
      usg_unsupported_site_desc="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.getCollection('site').find({\"_id\":ObjectId('${usg_unsupported_site_object_id}')})${mongosuffix}" 2> /dev/null | sed 's/\(ObjectId(\|)\|NumberLong(\)\|ISODate(//g' 2> /dev/null | jq -r '.[].desc' 2> /dev/null)"
      if [[ "$(jq -r ".[${usg_unsupported_site_number}].connected_at" /tmp/EUS/requirement/usg_unsupported_notice 2> /dev/null)" -ge "1" ]]; then usg_unsupported_device_status="Online (connected)"; else usg_unsupported_device_status="Offline (disconnected)"; fi
      if [[ "${usg_unsupported_site_number}" == "0" ]]; then echo -e "${GRAY_R}#${RESET} The script detected the following UniFi Security Gateways on your setup: \\n"; fi
      echo -e "${GRAY_R}#${RESET} ${usg_unsupported_model} (${usg_unsupported_mac}) was detected on ${usg_unsupported_site_desc}, and it's currently ${usg_unsupported_device_status}..."
      ((usg_unsupported_site_number=usg_unsupported_site_number+1))
      if [[ "${usg_unsupported_site_number}" == "${usg_unsupported_site_count_max}" && "$((usg_unsupported_site_count - usg_unsupported_site_count_max))" != "0" ]]; then echo -e "\\n${GRAY_R}#${RESET} Along with $((usg_unsupported_site_count - usg_unsupported_site_count_max)) other sites that contain UniFi Security Gateway models..."; fi
    done
    echo -e "\\n${GRAY_R}#${RESET} Please note that the UniFi Security Gateways are no longer officially supported. If you proceed with the"
    echo -e "${GRAY_R}#${RESET} upgrade, you'll no longer be able to make any further configuration changes involving these gateways. \\n"
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to proceed with the upgrade and lose configuration control for these devices? (y/N) ' yes_no
      case "$yes_no" in
          [Yy]*)
             if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
               jq '.scripts."'"${script_name}"'" |= . + {"tasks": (.tasks + {"usg-unsupported-notice ('"$(date +%Y%m%d_%H%M_%s)"')":[{"user-warned":"true"}]})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
             else
               jq '.scripts["'"${script_name}"'"] |= (.tasks += {"usg-unsupported-notice ('"$(date +%Y%m%d_%H%M_%s)"')": [{"user-warned":"true"}]})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
             fi
             eus_database_move
             break;;
          [Nn]*|"")
             if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
               jq '.scripts."'"${script_name}"'" |= . + {"tasks": (.tasks + {"usg-unsupported-notice ('"$(date +%Y%m%d_%H%M_%s)"')":[{"user-cancelled":"true"}]})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
             else
               jq '.scripts["'"${script_name}"'"] |= (.tasks += {"usg-unsupported-notice ('"$(date +%Y%m%d_%H%M_%s)"')": [{"user-cancelled":"true"}]})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
             fi
             eus_database_move
             cancel_script
             break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  else
    echo -e "${GREEN}#${RESET} Your setup doesn't appear to have any USG models, we're good! \\n"; sleep 3
  fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                            OS Update                                                                                            #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

mongodb_upgrade_check() {
  while read -r mongodb_upgrade_check_package; do
    # shellcheck disable=SC2016
    mongodb_upgrade_check_from_version="$("$(which dpkg)"-query --showformat='${Version}' --show "${mongodb_upgrade_check_package}" | sed "s/.*://" | sed "s/-.*//g" | sed "s/\.//g")"
    mongodb_upgrade_check_to_version="$(apt-cache madison "${mongodb_upgrade_check_package}" 2>/dev/null | awk '{print $3}' | sort -V | tail -n 1 | sed 's/.*://' | sed 's/-.*//g' | sed 's/\.//g')"
    if [[ "${mongodb_upgrade_check_to_version::2}" -gt "${mongodb_upgrade_check_from_version::2}" ]]; then
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Preventing ${mongodb_upgrade_check_package} from upgrading..."
      if echo "${mongodb_upgrade_check_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"; then
        echo -e "${GREEN}#${RESET} Successfully prevented ${mongodb_upgrade_check_package} from upgrading! \\n"
      else
        echo -e "${RED}#${RESET} Failed to prevent ${mongodb_upgrade_check_package} from upgrading...\\n"
        if [[ "${mongodb_upgrade_check_remove_old_mongo_repo}" != 'true' ]]; then remove_older_mongodb_repositories; mongodb_upgrade_check_remove_old_mongo_repo="true"; run_apt_get_update_with_sha1_fallback; fi
      fi
    fi
  done < <("$(which dpkg)" -l | awk '{print $1,$2}' | awk '/ii.*mongo/ {print $2}' | sed 's/:.*//')
}

os_upgrade() {
  cleanup_codename_mismatch_repos
  remove_apt_options="true"
  get_apt_options
  rm --force /tmp/EUS/dpkg/unifi_list &> /dev/null
  rm --force /tmp/EUS/dpkg/mongodb_list &> /dev/null
  rm --force /tmp/EUS/upgrade/upgrade_list &> /dev/null
  header
  echo -e "${GRAY_R}#${RESET} You're about to upgrade/update the OS with all it's packages, I recommend"
  echo -e "${GRAY_R}#${RESET} creating a backup/snapshot of the current state of the machine/VM.\\n"
  echo -e " [   ${WHITE_R}1${RESET}   ]  |  Continue with the upgrade/update"
  if [[ "${network_server_host}" == "true" ]]; then
    echo -e " [   ${WHITE_R}2${RESET}   ]  |  Create a UniFi Network Application backup before the upgrade/update"
    echo -e " [   ${WHITE_R}3${RESET}   ]  |  Cancel"
  else
    echo -e " [   ${WHITE_R}2${RESET}   ]  |  Cancel"
  fi
  echo ""
  read -rp $'Your choice | \033[39m' OS_EASY_UPDATE
  if [[ "${network_server_host}" == "true" ]]; then
    case "$OS_EASY_UPDATE" in
      1*) ;;
      2*)
        header
        echo -e "${GRAY_R}#${RESET} Starting the UniFi Network Application backup.\n\n"
        unifi_credentials
        unifi_login
        if [[ "${unifi_backup_cancel}" != 'true' ]]; then
          debug_check
          unifi_list_sites
          unifi_backup
          unifi_backup_check
        fi
        unifi_logout
        login_cleanup
        ;;
      3|*) cancel_script ;;
    esac
  else
    case "$OS_EASY_UPDATE" in
      1*) ;;
      2|*) cancel_script ;;
    esac
  fi
  header
  echo -e "${GRAY_R}#${RESET} Starting the OS update/upgrade.\\n"
  sleep 2
  while read -r service; do
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Preventing ${service} from upgrading..."
    if echo "${service} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"; then echo -e "${GREEN}#${RESET} Successfully prevented ${service} from upgrading! \\n"; else abort_reason="Failed to prevent ${service} from upgrading."; abort; fi
  done < <("$(which dpkg)" -l | awk '/unifi/ {print $2}' | awk -F '[:]' '{print $1}')
  run_apt_get_update_with_sha1_fallback
  mongodb_upgrade_check
  sleep 5 && header
  echo -e "${GRAY_R}#${RESET} Upgrading the packages on your machine...\\n${GRAY_R}#${RESET} Below you will see a few of the packages that will upgrade...\\n"
  rm --force /tmp/EUS/upgrade/upgrade_list &> /dev/null
  { apt-get --just-print upgrade 2>&1 | perl -ne 'if (/Inst\s([\w,\-,\d,\.,~,:,\+]+)\s\[([\w,\-,\d,\.,~,:,\+]+)\]\s\(([\w,\-,\d,\.,~,:,\+]+)\)? /i) {print "$1 ( \e[1;34m$2\e[0m -> \e[1;32m$3\e[0m )\n"}';} | while read -r line; do echo -en "${GRAY_R}-${RESET} ${line}\\n"; echo -en "${line}\\n" | awk '{print $1}' &>> /tmp/EUS/upgrade/upgrade_list; done;
  if [[ -f /tmp/EUS/upgrade/upgrade_list ]]; then number_of_updates=$(wc -l < /tmp/EUS/upgrade/upgrade_list); else number_of_updates='0'; fi
  if [[ "${number_of_updates}" == '0' ]]; then echo -e "${GRAY_R}#${RESET} There are no packages that need an upgrade..."; fi
  sleep 3
  echo -e "\\n${GRAY_R}----${RESET}\\n"
  if [[ -f /tmp/EUS/upgrade/upgrade_list && -s /tmp/EUS/upgrade/upgrade_list ]]; then
    while read -r package; do
      check_dpkg_lock
      echo -e "\\n------- updating ${package} ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/upgrade.log"
      echo -ne "\\r${GRAY_R}#${RESET} Updating package ${package}..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' --only-upgrade install "${package}" 2>&1 | tee -a "${eus_dir}/logs/upgrade.log" > /tmp/EUS/apt/install.log; then
        if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then echo -e "\\r${GREEN}#${RESET} Successfully updated package ${package}!"; fi
      elif tail -n1 /usr/lib/EUS/logs/upgrade.log | grep -ioq "Packages were downgraded and -y was used without --allow-downgrades" "${eus_dir}/logs/upgrade.log"; then
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' --only-upgrade --allow-downgrades install "${package}" 2>&1 | tee -a "${eus_dir}/logs/upgrade.log" > /tmp/EUS/apt/install.log; then
          if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then
            echo -e "\\r${GREEN}#${RESET} Successfully updated package ${package}!"
            continue
          else
            echo -e "\\r${RED}#${RESET} Something went wrong during the update of package ${package}... \\n${RED}#${RESET} The script will continue with an apt-get upgrade...\\n"
            break
          fi
        fi
        echo -e "\\r${RED}#${RESET} Something went wrong during the update of package ${package}... \\n${RED}#${RESET} The script will continue with an apt-get upgrade...\\n"
        break
      fi
    done < /tmp/EUS/upgrade/upgrade_list
    echo ""
  fi
  if ls /tmp/EUS/apt/*.log 1> /dev/null 2>&1; then check_package_cache_file_corruption; check_extended_states_corruption; https_died_unexpectedly_check; check_time_date_for_repositories; cleanup_malformed_repositories; cleanup_duplicated_repositories; cleanup_unavailable_repositories; cleanup_conflicting_repositories; if [[ "${repository_changes_applied}" == 'true' ]]; then unset repository_changes_applied; run_apt_get_update_with_sha1_fallback; fi; fi
  check_dpkg_lock
  echo -e "\\n------- apt-get upgrade ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/upgrade.log"
  echo -e "${GRAY_R}#${RESET} Running apt-get upgrade..."
  if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' upgrade 2>&1 | tee -a "${eus_dir}/logs/upgrade.log" > /tmp/EUS/apt/upgrade.log; then if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then echo -e "${GREEN}#${RESET} Successfully ran apt-get upgrade! \\n"; else echo -e "${RED}#${RESET} Failed to run apt-get upgrade... \\n"; fi; fi
  check_dpkg_lock
  echo -e "\\n------- apt-get dist-upgrade ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/upgrade.log"
  echo -e "${GRAY_R}#${RESET} Running apt-get dist-upgrade..."
  if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' dist-upgrade 2>&1 | tee -a "${eus_dir}/logs/upgrade.log" > /tmp/EUS/apt/dist-upgrade.log; then if [[ "${PIPESTATUS[0]}" -eq "0" ]]; then echo -e "${GREEN}#${RESET} Successfully ran apt-get dist-upgrade! \\n"; else echo -e "${RED}#${RESET} Failed to run apt-get dist-upgrade... \\n"; fi; fi
  echo -e "${GRAY_R}#${RESET} Running apt-get autoremove..."
  if apt-get -y autoremove &>> "${eus_dir}/logs/apt-cleanup.log"; then echo -e "${GREEN}#${RESET} Successfully ran apt-get autoremove! \\n"; else echo -e "${RED}#${RESET} Failed to run apt-get autoremove"; fi
  echo -e "${GRAY_R}#${RESET} Running apt-get autoclean..."
  if apt-get -y autoclean &>> "${eus_dir}/logs/apt-cleanup.log"; then echo -e "${GREEN}#${RESET} Successfully ran apt-get autoclean! \\n"; else echo -e "${RED}#${RESET} Failed to run apt-get autoclean"; fi
  check_dpkg_lock
  if [[ -f /tmp/EUS/dpkg/unifi_list && -s /tmp/EUS/dpkg/unifi_list ]]; then
    while read -r service; do
      echo "${service} install" | "$(which dpkg)" --set-selections 2> /dev/null
    done < /tmp/EUS/dpkg/unifi_list
  fi
  if [[ -f /tmp/EUS/dpkg/mongodb_list && -s /tmp/EUS/dpkg/mongodb_list ]]; then
    while read -r service; do
      echo "${service} install" | "$(which dpkg)" --set-selections 2> /dev/null
    done < /tmp/EUS/dpkg/mongodb_list
  fi
  rm --force /tmp/EUS/dpkg/unifi_list &> /dev/null
  rm --force /tmp/EUS/dpkg/mongodb_list &> /dev/null
  rm --force /tmp/EUS/upgrade/upgrade_list &> /dev/null
  sleep 5
  daemon_reexec
  os_update_finish
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                Alerts and Events Archive/Delete                                                                                 #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

are_you_sure() {
  header_red
  read -rp $'\033[39m#\033[0m Do you you want to proceed with '"${are_you_sure_var}"'? (y/N) ' yes_no
  case "$yes_no" in
     [Nn]*|"") are_you_sure_proceed="no";;
     [Yy]*) are_you_sure_proceed="yes";;
	 *)
       header_red
       echo -e "${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n" && sleep 3
       are_you_sure;;
  esac
  if [[ "${are_you_sure_proceed}" == 'no' ]]; then
    header_red
    echo -e "${GRAY_R}#${RESET} Cancelling operation: ${are_you_sure_var}"
    eus_exit 1
  fi
}

alert_event_option() {
  header
  echo -e "${GRAY_R}#${RESET} Please take an option below."
  echo -e "${GRAY_R}#${RESET} Note: Archiving/Deleting events, alarms and alerts can take a long time on big setups.\\n"
  echo -e " [   ${WHITE_R}1${RESET}   ]  |  Archive all Alarms"
  echo -e " [   ${WHITE_R}2${RESET}   ]  |  Delete all Events"
  echo -e " [   ${WHITE_R}3${RESET}   ]  |  Delete all Alarms"
  echo -e " [   ${WHITE_R}4${RESET}   ]  |  Delete all Alerts"
  echo -e " [   ${WHITE_R}5${RESET}   ]  |  Delete all Events, Alarms and Alerts"
  echo -e " [   ${WHITE_R}6${RESET}   ]  |  Cancel Script\\n\\n"
  read -rp $'Your choice | \033[39m' alert_event_option_var
  case "$alert_event_option_var" in
      1*)
        are_you_sure_var="archiving all alarms"
        are_you_sure
        if [[ "${are_you_sure_proceed}" == 'yes' ]]; then
          header
          echo -e "${GRAY_R}#${RESET} Archiving the alarms..."
          alarm_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('alarm') !== -1" 2> /dev/null)"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              modified_count="$("${mongocommand}" --quiet --port 27117 ace --eval ''"${mongoprefix}"'db.alarm.updateMany({},{"$set": {"archived": true}}) )' | jq '."modifiedCount"')"
              echo -e "${GREEN}#${RESET} Successfully archived ${modified_count} alarms..."
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          else
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.update({},{$set: {"archived": true}},{multi: true})' | awk '{ nModified=$10 ; print "\033[1;32m#\033[0m Successfully archived " nModified " alarms" }' # nModified
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          fi
          echo -e "\\n"
          sleep 5
        fi;;
      2*)
        are_you_sure_var="deleting all events"
        are_you_sure
        if [[ "${are_you_sure_proceed}" == 'yes' ]]; then
          header
          echo -e "${GRAY_R}#${RESET} Deleting all events...\\n"
          event_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('event') !== -1" 2> /dev/null)"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            if [[ "${event_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.event.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} events..."
            else
              echo -e "${YELLOW}#${RESET} The event collection couldn't be found in the database, skipping..."
            fi
          else
            if [[ "${event_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.event.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " events" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The event collection couldn't be found in the database, skipping..."
            fi
          fi
          echo -e "\\n"
          sleep 5
        fi;;
      3*)
        are_you_sure_var="deleting all alarms"
        are_you_sure
        if [[ "${are_you_sure_proceed}" == 'yes' ]]; then
          header
          echo -e "${GRAY_R}#${RESET} Deleting all alarms...\\n"
          alarm_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('alarm') !== -1" 2> /dev/null)"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alarm.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} alarms..."
            else
              echo -e "${YELLOW}#${RESET} The alarm collection couldn't be found in the database, skipping..."
            fi
          else
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " alarms" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The alarm collection couldn't be found in the database, skipping..."
            fi
          fi
          echo -e "\\n"
          sleep 5
        fi;;
      4*)
        are_you_sure_var="deleting all alerts"
        are_you_sure
        if [[ "${are_you_sure_proceed}" == 'yes' ]]; then
          header
          echo -e "${GRAY_R}#${RESET} Deleting all alerts..."
          alert_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('alert') !== -1" 2> /dev/null)"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            if [[ "${alert_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alert.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} alerts..."
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          else
            if [[ "${alert_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.alert.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " alerts" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          fi
          echo -e "\\n"
          sleep 5
        fi;;
      5*)
        are_you_sure_var="deleting all events, alarms and alerts"
        are_you_sure
        if [[ "${are_you_sure_proceed}" == 'yes' ]]; then
          header
          echo -e "${GRAY_R}#${RESET} Deleting all events, alarms and alerts..."
          event_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('event') !== -1" 2> /dev/null)"
          alarm_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('alarm') !== -1" 2> /dev/null)"
          alert_collection_available="$("${mongocommand}" --quiet --port 27117 --eval "use('ace'); db.getCollectionNames().indexOf('alert') !== -1" 2> /dev/null)"
          if [[ "${mongodb_server_version::2}" -gt "30" ]]; then
            if [[ "${event_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.event.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} events..."
            else
              echo -e "${YELLOW}#${RESET} The event collection couldn't be found in the database, skipping..."
            fi
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alarm.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} alarms..."
            else
              echo -e "${YELLOW}#${RESET} The alarm collection couldn't be found in the database, skipping..."
            fi
            if [[ "${alert_collection_available}" == 'true' ]]; then
              deleted_count="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.alert.deleteMany({}) )" | jq '."deletedCount"')"
              echo -e "${GREEN}#${RESET} Successfully deleted ${deleted_count} alerts..."
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          else
            if [[ "${event_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.event.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " events" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The event collection couldn't be found in the database, skipping..."
            fi
            if [[ "${alarm_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.alarm.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " alarms" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The alarm collection couldn't be found in the database, skipping..."
            fi
            if [[ "${alert_collection_available}" == 'true' ]]; then
              # shellcheck disable=SC2016
              "${mongocommand}" --quiet --port 27117 ace --eval 'db.alert.remove({},{multi: true})' | awk '{ nRemoved=$4 ; print "\033[1;32m#\033[0m Successfully deleted " nRemoved " alerts" }' # nRemoved
            else
              echo -e "${YELLOW}#${RESET} The alert collection couldn't be found in the database, skipping..."
            fi
          fi
          echo -e "\\n"
          sleep 5
        fi;;
      6*) cancel_script;;
	  *)
        header_red
        echo -e "${GRAY_R}#${RESET} '${alert_event_option_var}' is not a valid option..." && sleep 2
        alert_event_option;;
  esac
  sleep 3
  event_alert_archive_delete_finish
}

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                               Custom UniFi Network Application Download                                                                #
#                                                                                                                                                                        #
##########################################################################################################################################################################

custom_url_question() {
  if [[ "${unifi_deb_dl_failed}" != 'true' ]]; then header; fi
  if [[ "${unifi_database_version_newer}" == 'true' ]]; then 
    echo -e "${YELLOW}#${RESET} Your UniFi Network Application database is already migrated to version ${unifi_database_version}...\\n${GRAY_R}#${RESET} Please enter a UniFi Network Application version ${unifi_database_version} or newer download URL below."
  else
    echo -e "${GRAY_R}#${RESET} Please enter the UniFi Network Application download URL below."
  fi
  read -rp $'\033[39m#\033[0m ' custom_download_url
  if [[ "${unifi_deb_dl_failed}" != 'true' ]]; then custom_url_download_check; elif [[ "${unifi_deb_dl_failed}" == 'true' ]]; then mongodb_upgrade_custom_unifi_download_url_check; fi
}

mongodb_upgrade_custom_unifi_download_url_check() {
  eus_tmp_deb_name="unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}"
  eus_tmp_deb_var="unifi_temp"
  eus_tmp_directory_check
  echo -e "\\n${GRAY_R}#${RESET} Checking if you provided a correct download link for UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}..."
  echo -e "$(date +%F-%T.%6N) | Downloading ${custom_download_url} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_download.log"
  if ! curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${custom_download_url}" &>> "${eus_dir}/logs/unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_download.log"; then
    echo -e "${RED}#${RESET} Unable to download UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} from the URL you specified... \\n"
    sleep 3
    custom_url_question
  else
    "$(which dpkg)" -I "${unifi_temp}" | awk '{print tolower($0)}' &> "${unifi_temp}.tmp"
    package_details=$(awk '/package:/{print$2}' "${unifi_temp}.tmp")
    package_maintainer=$(awk '/maintainer/{print$2}' "${unifi_temp}.tmp")
    custom_application_version=$(awk '/version:/{print$2}' "${unifi_temp}.tmp" | awk -F"-" '{print $1}')
    if awk '/description:/{print}' "${unifi_temp}.tmp" | cut -d":" -f2 | grep -siq "unifi os network"; then
      unifi_os_package="true"
    elif [[ "${unifi_core_system}" == 'true' ]] && [[ "${package_details}" != 'unifi-native' ]]; then
      if [[ "${custom_application_version_first_digit}" -lt '7' ]] || [[ "${custom_application_version_first_digit}" == '7' ]] && [[ "${custom_application_version_second_digit}" -lt "6" ]]; then
        unifi_os_package="true"
      fi
    fi
    rm --force "${unifi_temp}.tmp" &> /dev/null
	if [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]] && [[ "${unifi_os_package}" != 'true' ]] && [[ "${package_details}" != 'unifi-native' ]] && [[ "${custom_application_version}" == "${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" ]]; then
      unifi_deb_dl="${custom_download_url}"
      unifi_deb_md5="$(md5sum "$unifi_temp" | awk '{print $1}')"
    else
      if ! [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]]; then
        echo -e "${RED}#${RESET} You did not provide a UniFi Network Application that is maintained by Ubiquiti ( UniFi )... \\n"
      elif [[ "${custom_application_version}" != "${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}" ]]; then
        echo -e "${RED}#${RESET} You did not provide a UniFi Network Application version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}... \\n"
      else
        echo -e "${RED}#${RESET} You did not provide the correct UniFi Network Application for your system... \\n"
      fi
      while true; do
        read -rp $'\033[39m#\033[0m Would you like to provide another download link? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"") unset unifi_os_package; custom_url_question; break;;
            [Nn]*) break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  fi
}

custom_url_upgrade_check() {
  if [[ -z "${custom_application_version}" ]]; then custom_application_version="$(echo "${custom_download_url}" | grep -io "5.*\\|6.*\\|7.*\\|8.*\\|9.*\\|10.*" | sed 's/-.*//g' | sed 's/\/.*//g')"; fi
  current_application_version="$("$(which dpkg)" -l | awk '$2 == "unifi" {print $3}' | sed 's/-.*//g')"
  if [[ -e "/usr/lib/unifi/data/db/version" ]]; then
    unifi_database_version="$(grep -E '^[0-9.]+$' "/usr/lib/unifi/data/db/version")"
    if [[ "${current_application_version}" != "${unifi_database_version}" ]]; then
      if [[ "$(echo "${unifi_database_version}" | awk -F. '{print $1$2}')" -ge "$(echo "${custom_application_version}" | awk -F. '{print $1$2}')" ]] && [[ "$(echo "${unifi_database_version}" | awk -F. '{print $3}')" -gt "$(echo "${custom_application_version}" | awk -F. '{print $3}')" ]]; then
        unifi_database_version_newer="true"
        custom_url_question
        return
      fi
    fi
  fi
  custom_application_digit_1="$(echo "${custom_application_version}" | cut -d'.' -f1)"
  custom_application_digit_2="$(echo "${custom_application_version}" | cut -d'.' -f2)"
  custom_application_digit_3="$(echo "${custom_application_version}" | cut -d'.' -f3)"
  current_application_digit_1="$(echo "${current_application_version}" | cut -d'.' -f1)"
  current_application_digit_2="$(echo "${current_application_version}" | cut -d'.' -f2)"
  current_application_digit_3="$(echo "${current_application_version}" | cut -d'.' -f3)"
  if [[ "${custom_application_digit_1}" -gt "${current_application_digit_1}" ]]; then application_upgrade="yes"; fi
  if [[ "${custom_application_digit_1}" == "${current_application_digit_1}" && "${custom_application_digit_2}" -gt "${current_application_digit_2}" ]]; then application_upgrade="yes"; fi
  if [[ "${custom_application_digit_1}" == "${current_application_digit_1}" && "${custom_application_digit_2}" == "${current_application_digit_2}" && "${custom_application_digit_3}" -gt "${current_application_digit_3}" ]]; then application_upgrade="yes"; fi
  if [[ "${custom_application_digit_1}.${custom_application_digit_2}.${custom_application_digit_3}" == "${current_application_digit_1}.${current_application_digit_2}.${current_application_digit_3}" ]]; then application_upgrade="match"; fi
  if [[ "${application_upgrade}" == 'yes' ]]; then
    first_digit_unifi="${custom_application_digit_1}"
    second_digit_unifi="${custom_application_digit_2}"
    third_digit_unifi="${custom_application_digit_3}"
    if [[ "${cloudkey_generation}" == "1" ]]; then
      if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '3' ]]; then
        header_red
        echo -e "${GRAY_R}#${RESET} UniFi Network Application ${custom_application_digit_1}.${custom_application_digit_2}.${custom_application_digit_3} is not supported on your Gen1 UniFi Cloudkey (UC-CK)."
        echo -e "${GRAY_R}#${RESET} The latest supported version on your Cloudkey is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=7.2" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
        echo -e "${GRAY_R}#${RESET} Consider upgrading to a Gen2 Cloudkey:"
        echo -e "${GRAY_R}#${RESET} UniFi Cloud Key Gen2       | https://store.ui.com/products/unifi-cloud-key-gen2"
        echo -e "${GRAY_R}#${RESET} UniFi Cloud Key Gen2 Plus  | https://store.ui.com/products/unifi-cloudkey-gen2-plus\\n\\n"
        author
        eus_exit 0
      fi
    fi
    if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
      if [[ "$(getconf LONG_BIT)" == '32' ]]; then
        header_red
        mongodb_server_version="$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')"
        if [[ "${mongodb_server_version::2}" -le "25" ]]; then unifi_latest_supported_version="7.3"; else unifi_latest_supported_version="7.4"; fi
        echo -e "${GRAY_R}#${RESET} Your 32-bit system/OS is no longer supported by UniFi Network Application ${custom_application_version}!"
        echo -e "${GRAY_R}#${RESET} The latest supported version on your system/OS is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older..."
        echo -e "${GRAY_R}#${RESET} Consider upgrading to a 64-bit system/OS!\\n\\n"
        author
        eus_exit 0
      fi
    fi
    if [[ "${unifi_core_system}" != 'true' ]]; then
      if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '4' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
        if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
          minimum_required_mongodb_version_dot="3.6"
          minimum_required_mongodb_version="36"
          unifi_latest_supported_version_number="7.4"
        elif [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '4' ]]; then
          minimum_required_mongodb_version_dot="2.6"
          minimum_required_mongodb_version="26"
          unifi_latest_supported_version_number="7.3"
        fi
        mongodb_server_version="$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')"
        if [[ "${mongodb_server_version::2}" -lt "${minimum_required_mongodb_version}" ]]; then
          if [[ "${unifi_core_system}" == 'true' ]]; then
            if [[ "${os_codename}" == 'stretch' ]]; then
              header_red
              echo -e "${GRAY_R}#${RESET} UniFi Network Application ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} requires a newer version of UniFi OS."
              echo -e "${GRAY_R}#${RESET} The latest version that you can run with UniFi OS version $(cut -d'.' -f3,4,5 /usr/lib/version | sed 's/v//g') is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
              unifi_core_upgrade_message="true"
            else
              unifi_core_mongodb_upgrade_bypass="true"
            fi
          else
            header_red
            echo -e "${GRAY_R}#${RESET} UniFi Network Application ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} requires MongoDB ${minimum_required_mongodb_version_dot} or newer."
            echo -e "${GRAY_R}#${RESET} The latest version that you can run with MongoDB version $("$(which dpkg)" -l | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//') is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
            if [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34) && "${mongo_version_max}" == "36" && "${mongodb_upgrade_supported}" == 'true' ]] || [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42) && "${mongo_version_max}" == "44" && "${mongodb_upgrade_supported}" == 'true' ]]; then
              while true; do
                read -rp $'\033[39m#\033[0m Would you like to run the option to upgrade to MongoDB '"${mongo_version_max_with_dot}"'? (Y/n) ' yes_no
                case "$yes_no" in
                     [Yy]*|"")
                        unifi_update_mongodb_upgrade_process="true"
                        echo -e "${GRAY_R}#${RESET} OK... Starting the MongoDB Upgrade process..."
                        sleep 5
                        mongodb_upgrade
                        break;;
                     [Nn]*)
                        echo -e "${YELLOW}#${RESET} OK... Please re-execute the script when you feel ready!"
                        break;;
                     *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
                esac
              done
            else
              echo -e "${GRAY_R}#${RESET} The script will first update the UniFi Network Application to version $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) before updating to version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}... \\n"
	          sleep 5
              original_application_version="${custom_application_version}"
              application_version="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null)"
              application_upgrade_releases
              get_mongo_version_max
              application_version="${original_application_version}"
              application_upgrade_releases
              return 0
            fi
          fi
          if [[ "$(getconf LONG_BIT)" == '32' ]]; then
            echo -e "${GRAY_R}#${RESET} You're using a 32-bit OS.. please switch over to a 64-bit OS.\\n\\n"
          fi
          if [[ "${unifi_update_mongodb_upgrade_process_success}" != 'true' && "${unifi_core_mongodb_upgrade_bypass}" != 'true' ]]; then
            author
            eus_exit 0
          fi
        fi
      fi
    fi
    if [[ "$(command -v jq)" ]]; then supported_upgrade_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/supported-upgrade?status" 2> /dev/null | jq -r '.availability' 2> /dev/null)"; else supported_upgrade_api_status="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/supported-upgrade?status" 2> /dev/null | grep -oP '(?<="availability":")[^"]+')"; fi
    if [[ "${supported_upgrade_api_status}" == "OK" ]]; then
      if [[ "$(command -v jq)" ]]; then net_update_supported="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/supported-upgrade?app=network&current_version=${current_application_version}&new_version=${custom_application_version}" 2> /dev/null | jq -r '.supported' 2> /dev/null | sed '/null/d' 2> "${eus_dir}/logs/glennr-api.log")"; else net_update_supported="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/supported-upgrade?app=network&current_version=${current_application_version}&new_version=${custom_application_version}" 2> /dev/null | grep -oP '(?<="supported":")[^"]+')"; fi
      if [[ "${net_update_supported}" == 'true' ]]; then
        custom_url_install
      elif [[ "${net_update_supported}" == 'false' ]]; then
        echo -e "\\n${GRAY_R}----${RESET}\\n"
        echo -e "${GRAY_R}#${RESET} You're about to perform a unsupported UniFi Network Application update from \"${current_application_version}\" to \"${custom_application_version}\"..."
        echo -e "${GRAY_R}#${RESET} Canceling the script..."; sleep 3; cancel_script
      fi
    else
      echo -e "\\n${GRAY_R}----${RESET}\\n"
      echo -e "${GRAY_R}#${RESET} You're about to upgrade your UniFi Network Application from \"${current_application_version}\" to \"${custom_application_version}\"."
      while true; do
        read -rp $'\033[39m#\033[0m Did you confirm that this upgrade is supported? (y/N) ' yes_no
        case "$yes_no" in
            [Yy]*) custom_url_install; break;;
            [Nn]*|"") echo -e "${GRAY_R}#${RESET} Canceling the script.."; sleep 3; cancel_script; break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  elif [[ "${application_upgrade}" == 'match' ]]; then
    header
	echo -e "${GRAY_R}#${RESET} Your UniFi Network Application is already running \"${current_application_version}\"...\\n\\n"
    author
    eus_exit 0
  elif [[ "${application_upgrade}" != 'yes' ]]; then
    header_red
	echo -e "${GRAY_R}#${RESET} You were about to downgrade your UniFi Network Application from \"${current_application_version}\" to \"${custom_application_version}\".. Cancelling this upgrade..\\n\\n"
    author
    eus_exit 0
  fi
}

custom_url_download_check() {
  eus_tmp_deb_name="${unifi_deb_file_name}"
  eus_tmp_deb_var="unifi_temp"
  eus_tmp_directory_check
  header
  echo -e "${GRAY_R}#${RESET} Downloading the UniFi Network Application release..."
  echo -e "$(date +%F-%T.%6N) | Downloading ${custom_download_url} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi_custom_url_download.log"
  if ! curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${custom_download_url}" &>> "${eus_dir}/logs/unifi_custom_url_download.log"; then
    header_red
    echo -e "${GRAY_R}#${RESET} The URL you provided cannot be downloaded.. Please provide a working URL."
    sleep 3
    custom_url_question
  else
    "$(which dpkg)" -I "${unifi_temp}" | awk '{print tolower($0)}' &> "${unifi_temp}.tmp"
    package_details="$(awk '/package:/{print$2}' "${unifi_temp}.tmp")"
    package_maintainer="$(awk '/maintainer/{print$2}' "${unifi_temp}.tmp")"
    custom_application_version="$(awk '/version:/{print$2}' "${unifi_temp}.tmp" | awk -F"-" '{print $1}')"
    custom_application_version_first_digit="$(echo "${custom_application_version}" | cut -d'.' -f1)"
    custom_application_version_second_digit="$(echo "${custom_application_version}" | cut -d'.' -f2)"
    #custom_application_version_third_digit="$(echo "${custom_application_version}" | cut -d'.' -f3)"
    if awk '/description:/{print}' "${unifi_temp}.tmp" | cut -d":" -f2 | grep -siq "unifi os network"; then
      unifi_os_package="true"
    elif [[ "${unifi_core_system}" == 'true' ]] && [[ "${package_details}" != 'unifi-native' ]]; then
      if [[ "${custom_application_version_first_digit}" -lt '7' ]] || [[ "${custom_application_version_first_digit}" == '7' ]] && [[ "${custom_application_version_second_digit}" -lt "6" ]]; then
        unifi_os_package="true"
      fi
    fi
    rm --force "${unifi_temp}.tmp" &> /dev/null
    if [[ "${package_details}" == 'unifi-native' ]] && [[ "${unifi_native_system}" == 'true' ]] && [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]]; then
      echo -e "${GREEN}#${RESET} Successfully downloaded the UniFi Native Network Application release!"
      sleep 2
      custom_url_upgrade_check
    elif [[ "${unifi_os_package}" == 'true' ]] && [[ "${unifi_core_system}" == 'true' ]] && [[ "${unifi_native_system}" != 'true' ]] && [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]]; then
      echo -e "${GREEN}#${RESET} Successfully downloaded the UniFi OS Network Application release!"
      sleep 2
      custom_url_upgrade_check
    elif [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]] && [[ "${unifi_os_package}" != 'true' ]] && [[ "${package_details}" != 'unifi-native' ]] && [[ "${unifi_core_system}" != 'true' ]]; then
      echo -e "${GREEN}#${RESET} Successfully downloaded the UniFi Network Application release!"
      sleep 2
      custom_url_upgrade_check
    else
      header_red
      if [[ "${unifi_native_system}" == 'true' ]] && [[ "${package_details}" != 'unifi-native' ]]; then
        echo -e "${GRAY_R}#${RESET} You did not provide a UniFi Native Network Application..."
      elif [[ "${unifi_core_system}" == 'true' ]] && [[ "${unifi_native_system}" != 'true' ]] && [[ "${unifi_os_package}" != 'true' ]]; then
        echo -e "${GRAY_R}#${RESET} You did not provide a UniFi OS Network Application..."
      elif [[ "${package_maintainer}" =~ (unifi|ubiquiti) ]]; then
        echo -e "${GRAY_R}#${RESET} You did not provide a UniFi Network Application that is maintained by Ubiquiti ( UniFi )..."
      else
        echo -e "${GRAY_R}#${RESET} You did not provide the correct UniFi Network Application for your system..."
      fi
      while true; do
        read -rp $'\033[39m#\033[0m Do you want to provide the script with anothe URL? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"") custom_url_question; break;;
            [Nn]*) break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  fi
}

custom_url_install() {
  db_version_check
  system_properties_check
  unifi_autobackup_dir_check
  keystore_alias_check
  #if [[ "${current_application_digit_1}" -lt "9" && "${custom_application_digit_1}" -ge "9" ]]; then usg_unsupported_notice; fi
  if [[ -s "/tmp/EUS/repository/unifi-repo-file" && "${release_stage}" == "S" ]]; then
    while read -r unifi_repo_file; do
      unifi_repo_file_version_current=$(grep -io "unifi-[0-9].[0-9]" "${unifi_repo_file}")
      unifi_repo_file_version_new="unifi-${custom_application_digit_1}.${custom_application_digit_2}"
      sed -i "s/${unifi_repo_file_version_current}/${unifi_repo_file_version_new}/g" "${unifi_repo_file}" &>> "${eus_dir}/logs/unifi_repo_file_update.log"
    done < /tmp/EUS/repository/unifi-repo-file
  fi
  java_install_check
  header
  check_service_overrides
  old_systemd_version_check
  check_service_timeoutsec_increase
  unifi_deb_package_modification
  ignore_unifi_package_dependencies
  if [[ "${current_application_digit_1}${current_application_digit_2}" -le "80" && "${custom_application_digit_1}${custom_application_digit_2}" -ge "81" ]]; then
    echo -e "${GRAY_R}#${RESET} Upgrading your UniFi Network Application from \"${current_application_version}\" to \"${custom_application_version}\" could take up to ${unifi_upgrade_estimate_duration}"
    echo -e "${GRAY_R}#${RESET} because it needs to migrate $("${mongocommand}" --quiet --port 27117 ace_stat --eval "${mongoprefix}db.dpi.stats() )" 2> /dev/null | jq '.count' 2> /dev/null) Traffic Identification records..."
  else
    echo -e "${GRAY_R}#${RESET} Upgrading your UniFi Network Application from \"${current_application_version}\" to \"${custom_application_version}\"..."
    echo -e "${GRAY_R}#${RESET} This process could take up to ${unifi_upgrade_estimate_duration}..."
  fi
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq '.scripts."'"${script_name}"'" |= if .["upgrade-path"] | index("'"${current_application_digit_1}.${current_application_digit_2}.${current_application_digit_3} > ${custom_application_digit_1}.${custom_application_digit_2}.${custom_application_digit_3}"'") | not then .["upgrade-path"] += ["'"${current_application_digit_1}.${current_application_digit_2}.${current_application_digit_3} > ${custom_application_digit_1}.${custom_application_digit_2}.${custom_application_digit_3}"'"] else . end' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq --arg script_name "$script_name" --arg current_app "$current_application_digit_1.$current_application_digit_2.$current_application_digit_3" --arg custom_app "$custom_application_digit_1.$custom_application_digit_2.$custom_application_digit_3" '.scripts[$script_name] |= (if .["upgrade-path"] | type == "array" | not then.["upgrade-path"] = []| .["upgrade-path"] += [$current_app + " > " + $custom_app]else.["upgrade-path"] |= (if map(select(. == ($current_app + " > " + $custom_app))) | length == 0 then. + [$current_app + " > " + $custom_app] else . end ) end )' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
  echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-update.log"
  check_dpkg_lock
  if [[ "${unifi_core_system}" != 'true' ]]; then
    echo "unifi unifi/has_backup boolean true" 2> /dev/null | debconf-set-selections
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i ${dpkg_ignore_depends_flag} "${unifi_temp}" &>> "${eus_dir}/logs/unifi-update.log" 2>&1 &
    update_progress_pid="$!"
    monitor_update_progress_pid "${update_progress_pid}"
    wait "${update_progress_pid}"
    update_progress_exit_code="$?"
  else
    "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${unifi_temp}" &>> "${eus_dir}/logs/unifi-update.log" 2>&1 &
    update_progress_pid="$!"
    monitor_update_progress_pid "${update_progress_pid}"
    wait "${update_progress_pid}"
    update_progress_exit_code="$?"
  fi
  if [[ "${update_progress_exit_code}" -eq "0" ]]; then
    echo -e "${GREEN}#${RESET} Successfully updated UniFi Network version from ${current_application_version} to ${custom_application_version}! \\n"
  else
    abort_reason="Failed to update the UniFi Network version from ${current_application_version} to ${custom_application_version}."
    abort
  fi
  sleep 3
  java_cleanup_not_required_versions
  rm --force "$unifi_temp" 2> /dev/null
  upgrade_finished network
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                     MongoDB Upgrade Process                                                                                     #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

mongodb_upgrade() {
  mongodb_upgrade_started_success_value="true"
  get_unifi_api_ports
  get_unifi_application_status
  if [[ "${application_up}" != "true" ]]; then
    start_time=$(date +%s); max_wait=300
    header_red
    echo -e "${YELLOW}#${RESET} The UniFi Network Application is not up and running yet...\n"
    echo -e "${GRAY_R}#${RESET} $(curl -sk --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."app_context_status"' 2> /dev/null | sed '/null/d')"
    if [[ "${noproxy_curl_argument_used}" == 'true' ]]; then
      until [[ "$(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq '.meta.up' 2> /dev/null)" == "true" ]]; do
        if (( $(date +%s) - start_time >= max_wait )); then header_red; echo -e "\n${RED}#${RESET} Timed out after 5 minutes waiting for UniFi Network Application to start."; return 1; fi
        if [[ "${net_not_started_message}" != 'true' ]]; then echo -e "\n${GRAY_R}#${RESET} It's performing the following actions..."; net_not_started_message="true"; fi
        echo -ne "\033[K${GRAY_R}#${RESET} $(curl "${noproxy_curl_argument[@]}" --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."app_context_message"' 2> /dev/null | sed '/null/d')...\r"
        sleep 5
      done
    else
      until [[ "$(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq '.meta.up' 2> /dev/null)" == "true" ]]; do
        if (( $(date +%s) - start_time >= max_wait )); then header_red; echo -e "\n${RED}#${RESET} Timed out after 5 minutes waiting for UniFi Network Application to start."; return 1; fi
        if [[ "${net_not_started_message}" != 'true' ]]; then echo -e "\n${GRAY_R}#${RESET} It's performing the following actions..."; net_not_started_message="true"; fi
        echo -ne "\033[K${GRAY_R}#${RESET} $(curl --silent --insecure --connect-timeout 1 "${status_api_protocol}://localhost:${dmport}/status" | jq -r '.meta."app_context_message"' 2> /dev/null | sed '/null/d')...\r"
        sleep 5
      done
    fi
  fi
  unifi_database_location="$(readlink -f /usr/lib/unifi/data/db)"
  unifi_database_location_user="$(stat -c "%U" "${unifi_database_location}")"
  unifi_database_location_group="$(stat -c "%G" "${unifi_database_location}")"
  unifi_logs_location="$(readlink -f /usr/lib/unifi/logs)"
  if [[ -z "${unifi_database_location}" ]]; then unifi_database_location="/usr/lib/unifi/data/db"; fi
  unifi_db_eus_dir="${eus_dir}"
  mongodb_upgrade_date="$(date +%Y%m%d_%H%M_%s)"
  mongodb_upgrade_from_version_with_dots="$("$(which dpkg)" -l | grep -E "(mongodb-server|mongodb-org-server|mongodb-10gen|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  mongodb_upgrade_from_version="$("$(which dpkg)" -l | grep -E "(mongodb-server|mongodb-org-server|mongodb-10gen|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  mongodb_org_upgrade_from_version_with_dots="$("$(which dpkg)" -l | grep -E "(mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  mongodb_org_upgrade_from_version="$("$(which dpkg)" -l | grep -E "(mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  mongodb_upgrade_mongodb_org_message="Updating"
  mongodb_upgrade_mongodb_org_message_2="updated"
  mongodb_upgrade_mongodb_org_message_3="update"
  if [[ "${mongodb_org_upgrade_from_version::2}" == "34" && "${mongo_version_max}" == '36' ]]; then
    mongodb_upgrade_without_export_import="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "42" && "${mongo_version_max}" == '44' ]]; then
    mongodb_upgrade_without_export_import="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "60" && "${mongo_version_max}" == '70' ]]; then
    mongodb_upgrade_without_export_import="true"
  elif [[ "${mongodb_org_upgrade_from_version::2}" == "70" && "${mongo_version_max}" == '80' ]]; then
    mongodb_upgrade_without_export_import="true"
  fi
  check_unifi_folder_permissions_state="before"
  check_unifi_folder_permissions
  if [[ "${glennr_compiled_mongod}" == 'true' ]]; then unset mongodb_upgrade_without_export_import; fi
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq '.scripts."'"${script_name}"'" |= . + {"tasks": (.tasks + {"mongodb-upgrade ('"${mongodb_upgrade_date}"')":[{"distribution":"'"${os_codename}"'","from":"'"${mongodb_upgrade_from_version_with_dots}"'","to":"'"${mongo_version_max_with_dot}"'","unifi-version":"'"${unifi}"'","Glenn R. MongoDB":"'"${glennr_compiled_mongod}"'"}]})}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq '.scripts["'"${script_name}"'"] |= (.tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [{"distribution": "'"${os_codename}"'", "from": "'"${mongodb_upgrade_from_version_with_dots}"'", "to": "'"${mongo_version_max_with_dot}"'", "unifi-version": "'"${unifi}"'", "Glenn R. MongoDB": "'"${glennr_compiled_mongod}"'"}]})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
  unifi_video="$("$(which dpkg)" -l | awk '$2 == "unifi-video" {print $3}' | sed 's/-.*//')"
  if "$(which dpkg)" -l | grep "unifi-video" | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU"; then
    if [[ "${mongo_version_max}" == '36' ]]; then
      first_digit_unifi_video="$(echo "${unifi_video}" | cut -d'.' -f1)"
      second_digit_unifi_video="$(echo "${unifi_video}" | cut -d'.' -f2)"
      if ! [[ "${first_digit_unifi_video}" -ge '3' && "${second_digit_unifi_video}" -ge '10' ]]; then
        check_apt_listbugs
        header_red
        echo -e "${RED}#${RESET} You need to upgrade UniFi-Video to 3.10.x or newer.."
        echo -e "${RED}#${RESET} Always backups prior to upgrading anything! \\n\\n"
        eus_exit 0
      fi
    else
      check_apt_listbugs
      header_red
      echo -e "${RED}#${RESET} You should run UniFi Video elsewhere.. or migrate to UniFi Protect..."
      echo -e "${RED}#${RESET} Exiting the script...\\n\\n"
      eus_exit 0
    fi
  fi
  if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then mongodb_upgrade_space_check; fi
  header
  echo -e "${GRAY_R}#${RESET} Checking if you already created a UniFi Network Application backup..."
  if [[ "${glennr_unifi_backup}" != 'success' ]]; then
    echo -e "${YELLOW}#${RESET} You didn't take a backup using the UniFi Easy Update Script..."
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to take a UniFi Network Application backup using the script? (Y/n) ' yes_no
      case "$yes_no" in
         [Yy]*|"")
            header
            echo -e "${GRAY_R}#${RESET} Starting the UniFi Network Application backup.\\n\\n"
            unifi_credentials
            unifi_login
            if [[ "${unifi_backup_cancel}" != 'true' ]]; then
              debug_check
              unifi_list_sites
              unifi_backup
              unifi_backup_check
            fi
            unifi_logout
            login_cleanup
            break;;
         [Nn]*)
            while true; do
              read -rp $'\033[39m#\033[0m Did you take a UniFi Network Application backup outside of the script? (y/N) ' yes_no
              case "$yes_no" in
                 [Yy]*)
                    header
                    echo -e "${GREEN}#${RESET} Alright, then we're good to go! \\n"
                    break;;
                 [Nn]*|"")
                    header_red
                    echo -e "${RED}#${RESET} Please take a backup of your UniFi Network Application and then run the script again. \\n"
                    eus_exit 1
                    break;;
                 *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
              esac
            done
            break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  else
    echo -e "${GREEN}#${RESET} You've already created a backup using the script! \\n"
  fi
  if "$(which dpkg)" -l "${gr_mongod_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_server_package_name="${gr_mongod_name}"
  else
    mongodb_server_package_name="mongodb-org-server"
  fi
  header
  if "$(which dpkg)" -l "${mongodb_server_package_name}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_org_version="$(dpkg-query --showformat='${version}' --show "${mongodb_server_package_name}" 2> /dev/null | sed 's/.*://' | sed 's/-.*//g')"
    mongodb_package_requirement_check="true"
    mongodb_package_libssl="mongodb-org-tools"
    mongodb_package_version_libssl="${mongodb_org_version}"
    libssl_installation_check
    if ! apt-cache policy mongodb-org-tools | grep -ioq "${mongodb_org_version}"; then remove_older_mongodb_repositories; add_mongodb_repo; fi
    if ! "$(which dpkg)" -l mongodb-org-tools 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
	  install_mongodb_org_tools="true"
      multiple_attempt_to_install_package_task="install"
	else
	  mongodb_org_tools_version="$(dpkg-query --showformat='${version}' --show mongodb-org-tools 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | sed 's/\.//g')"
      if [[ "${mongodb_org_tools_version}" != "${mongodb_org_version//./}" ]]; then install_mongodb_org_tools="true"; fi
      multiple_attempt_to_install_package_task="downgrade"
    fi
    if [[ "${install_mongodb_org_tools}" == 'true' ]]; then
      if "$(which dpkg)" -l mongo-tools 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Purging package mongo-tools..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "mongo-tools" &>> "${eus_dir}/logs/unifi-database-required.log"; then
          echo -e "${GREEN}#${RESET} Successfully purged mongo-tools! \\n"
        else
          echo -e "${RED}#${RESET} Failed to purge mongo-tools...\\n"
          if [[ -e "/var/lib/dpkg/info/mongo-tools.prerm" ]]; then eus_create_directories "dpkg"; mv "/var/lib/dpkg/info/mongo-tools.prerm" "${eus_dir}/dpkg/mongo-tools.prerm-${mongodb_upgrade_date}"; fi
          echo -e "${GRAY_R}#${RESET} Trying another method to get rid of mongo-tools..."
          if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "mongo-tools" &>> "${eus_dir}/logs/unifi-database-required.log"; then
            echo -e "${GREEN}#${RESET} Successfully removed mongo-tools! \\n"
            mongodb_upgrade_unifi_remove="true"
          else
            echo -e "${RED}#${RESET} Failed to force remove mongo-tools...\\n"
            abort_function_skip_reason="true"; abort_reason="Failed to purge mongo-tools."; abort
          fi
        fi
      fi
      te_mongodb_org_server_version="${mongodb_org_version//./}"
      if "$(which dpkg)" -l mongodb-org-database-tools-extra 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && [[ "${te_mongodb_org_server_version::2}" -lt "44" ]]; then
        mongodb_tools_extra_dependencies=()
        if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "mongodb-org-database$"; then mongodb_tools_extra_dependencies+=("mongodb-org-database"); fi
        if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "mongodb-org-tools$"; then mongodb_tools_extra_dependencies+=("mongodb-org-tools"); fi
        if "$(which dpkg)" -l | awk '{print $2}' | grep -ioq "mongodb-org$"; then mongodb_tools_extra_dependencies+=("mongodb-org"); fi
        if [[ "${#mongodb_tools_extra_dependencies[@]}" -gt 0 ]]; then tools_extra_dependency_extra_packages_message=", $(IFS=,; echo "${mongodb_tools_extra_dependencies[*]}" | sed 's/,/, /g; s/,\([^,]*\)$/ and\1/')"; fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Purging package mongodb-org-database-tools-extra${tools_extra_dependency_extra_packages_message}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "mongodb-org-database-tools-extra" "${mongodb_tools_extra_dependencies[@]}" &>> "${eus_dir}/logs/unifi-database-required.log"; then
          echo -e "${GREEN}#${RESET} Successfully purged mongodb-org-database-tools-extra${tools_extra_dependency_extra_packages_message}! \\n"
        else
          echo -e "${RED}#${RESET} Failed to purge mongodb-org-database-tools-extra${tools_extra_dependency_extra_packages_message}...\\n"
          abort_function_skip_reason="true"; abort_reason="Failed to purge mongodb-org-database-tools-extra${tools_extra_dependency_extra_packages_message}."; abort
        fi
      fi
      multiple_attempt_to_install_package_log="unifi-database-required"
      multiple_attempt_to_install_package_attempts_max="3"
      multiple_attempt_to_install_package_name="mongodb-org-tools"
      multiple_attempt_to_install_package_version_with_equal_sign="=${mongodb_org_version}"
      multiple_attempt_to_install_package
      get_apt_options
    fi
    if ! apt-cache policy mongodb-org-shell | grep -ioq "${mongodb_org_version}"; then remove_older_mongodb_repositories; add_mongodb_repo; fi
    if ! "$(which dpkg)" -l mongodb-org-shell 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
	  install_mongodb_org_shell="true"
      multiple_attempt_to_install_package_task="install"
	else
	  install_mongodb_org_shell="$(dpkg-query --showformat='${version}' --show mongodb-org-shell 2> /dev/null | sed 's/.*://' | sed 's/-.*//g' | sed 's/\.//g')"
      if [[ "${install_mongodb_org_shell}" != "${mongodb_org_version//./}" ]]; then install_mongodb_org_shell="true"; fi
      multiple_attempt_to_install_package_task="downgrade"
    fi
    if [[ "${install_mongodb_org_shell}" == 'true' ]]; then
      multiple_attempt_to_install_package_log="unifi-database-required"
      multiple_attempt_to_install_package_attempts_max="1"
      multiple_attempt_to_install_package_name="mongodb-org-shell"
      multiple_attempt_to_install_package_version_with_equal_sign="=${mongodb_org_version}"
      multiple_attempt_to_install_package
      get_apt_options
    fi
  fi
  if "$(which dpkg)" -l mongodb-server 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
    mongodb_server_ver="$("$(which dpkg)" -l | grep "mongodb-server" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
    if ! [[ "${mongodb_server_ver::2}" =~ (26|24) ]]; then
      if ! "$(which dpkg)" -l mongo-tools 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
        if "$(which dpkg)" -l mongodb-database-tools 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
          check_dpkg_lock
          echo -e "${GRAY_R}#${RESET} Purging package mongodb-database-tools..."
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "mongodb-database-tools" &>> "${eus_dir}/logs/unifi-database-required.log"; then
            echo -e "${GREEN}#${RESET} Successfully purged mongodb-database-tools! \\n"
          else
            echo -e "${RED}#${RESET} Failed to purge mongodb-database-tools... \\n"
            check_dpkg_lock
            echo -e "${GRAY_R}#${RESET} Trying another method to get rid of mongodb-database-tools..."
            if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "mongodb-database-tools" &>> "${eus_dir}/logs/unifi-database-required.log"; then
              echo -e "${GREEN}#${RESET} Successfully removed mongodb-database-tools! \\n"
            else
              echo -e "${RED}#${RESET} Failed to force remove mongodb-database-tools...\\n"
              abort_function_skip_reason="true"; abort_reason="Failed to purge mongodb-database-tools while attempting to install mongo-tools."; abort
            fi
          fi
        fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Installing mongo-tools..."
        if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongo-tools &>> "${eus_dir}/logs/unifi-database-required.log"; then
          echo -e "${RED}#${RESET} Failed to install mongo-tools...\\n"
          if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|sarah|serena|sonya|sylvia|tara|tessa|tina|tricia) ]]; then
            repo_component="main universe"
            repo_codename="xenial"
            get_repo_url
            add_repositories
            run_apt_get_update_with_sha1_fallback
          elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
            repo_component="main"
            repo_codename="stretch"
            get_repo_url
            add_repositories
            run_apt_get_update_with_sha1_fallback
          fi
          check_dpkg_lock
          check_unmet_dependencies
          echo -e "${GRAY_R}#${RESET} Trying to install mongo-tools for the second time..."
          if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongo-tools &>> "${eus_dir}/logs/unifi-database-required.log"; then
            echo -e "${RED}#${RESET} Failed to install mongo-tools in the second run...\\n"
            if [[ "${os_codename}" =~ (noble|oracular|plucky|questing|resolute|stonking) ]]; then
              repo_component="main"
              repo_codename="jammy"
              get_repo_url
              add_repositories
              run_apt_get_update_with_sha1_fallback
            fi
            echo -e "${GRAY_R}#${RESET} Trying to install mongo-tools for the third time..."
            mongo_last_attempt_type="tools"
            mongo_last_attempt
            if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then abort_reason="Failed to install mongo-tools through mongo_last_attempt function during the MongoDB Upgrade process."; abort_function_skip_reason="true"; abort; fi
          else
            echo -e "${GREEN}#${RESET} Successfully installed mongo-tools! \\n" && sleep 2
          fi
        else
          echo -e "${GREEN}#${RESET} Successfully installed mongo-tools! \\n" && sleep 2
        fi
      fi
    fi
    if ! "$(which dpkg)" -l mongodb-clients 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Installing mongodb-clients..."
      if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongodb-clients &>> "${eus_dir}/logs/unifi-database-required.log"; then
        echo -e "${RED}#${RESET} Failed to install mongodb-clients...\\n"
          if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy|kinetic|lunar|mantic|noble|oracular|plucky|questing|resolute|stonking|sarah|serena|sonya|sylvia|tara|tessa|tina|tricia) ]]; then
            repo_component="main universe"
            repo_codename="xenial"
            get_repo_url
            add_repositories
            run_apt_get_update_with_sha1_fallback
          elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye|bookworm|trixie|forky|unstable) ]]; then
            repo_component="main"
            repo_codename="stretch"
            get_repo_url
            add_repositories
            run_apt_get_update_with_sha1_fallback
          fi
        check_dpkg_lock
        check_unmet_dependencies
        echo -e "${GRAY_R}#${RESET} Trying to install mongodb-clients for the second time..."
        if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install mongodb-clients &>> "${eus_dir}/logs/unifi-database-required.log"; then
          echo -e "${RED}#${RESET} Failed to install mongodb-clients in the second run...\\n"
          echo -e "${GRAY_R}#${RESET} Trying to install mongodb-clients for the third time..."
          mongo_last_attempt_type="clients"
          mongo_last_attempt
          if [[ "${mongo_last_attempt_install_success}" != 'true' ]]; then abort_reason="Failed to install mongodb-clients through mongo_last_attempt function during the MongoDB Upgrade process."; abort_function_skip_reason="true"; abort; fi
        else
          echo -e "${GREEN}#${RESET} Successfully installed mongodb-clients! \\n" && sleep 2
        fi
      else
        echo -e "${GREEN}#${RESET} Successfully installed mongodb-clients! \\n" && sleep 2
      fi
    fi
  fi
  if [[ "${mongodb_upgrade_from_version::2}" -ge "32" ]]; then gzip_mongodb_option="--gzip"; fi
  if mongodump --help | grep -ioq "numParallelCollections"; then
    if [[ "$(awk '/MemFree/ { printf "%.0f \n", $2/1024/1024 }' /proc/meminfo)" -le "2" ]]; then
      numparallelcollections_mongodb_option="--numParallelCollections=1"
    else
      numparallelcollections_mongodb_option="--numParallelCollections=4"
    fi
  fi
  jq '.scripts["'"$script_name"'"].tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [.scripts["'"$script_name"'"].tasks["mongodb-upgrade ('"${mongodb_upgrade_date}"')"][0] + {"parameters":["'"${numparallelcollections_mongodb_option}"'","'"${gzip_mongodb_option}"'"]}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  eus_database_move
  echo -e "${GRAY_R}#${RESET} Checking what packages depend on MongoDB..."
  if [[ -e "/tmp/EUS/mongodb/reverse_depends" ]]; then rm --force "/tmp/EUS/mongodb/reverse_depends" &> /dev/null; fi
  if [[ -e "/tmp/EUS/mongodb/reverse_depends_no_check" ]]; then rm --force "/tmp/EUS/mongodb/reverse_depends_no_check" &> /dev/null; fi
  while read -r mongodb_package_depends; do
    apt-cache rdepends "${mongodb_package_depends}" | sed "/mongo/d" | sed "/Reverse Depends/d" | awk '!a[$0]++' | sed 's/|//g' | sed 's/ //g' | sed -e 's/unifi-video//g' -e 's/unifi//g' -e 's/libstdc++6//g' -e 's/golang-github-juju-testing-dev//g' -e '/^$/d' &>> /tmp/EUS/mongodb/reverse_depends_no_check
  done < <("$(which dpkg)" -l | grep "mongodb" | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print $2}')
  while read -r depends_mongodb_package; do
    if "$(which dpkg)" -l "${depends_mongodb_package}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then echo -e "${depends_mongodb_package}" &>> /tmp/EUS/mongodb/reverse_depends; fi
  done < /tmp/EUS/mongodb/reverse_depends_no_check
  if [[ -s /tmp/EUS/mongodb/reverse_depends ]]; then
    echo -e "${RED}#${RESET} The following services depend on MongoDB...\\n"
    while read -r service; do echo -e "${RED}-${RESET} ${service}"; done < /tmp/EUS/mongodb/reverse_depends
    echo -e "\\n${GRAY_R}#${RESET} NOTE: The packages/services listed above will also be removed if you proceed..."
    while true; do
      read -rp $'\033[39m#\033[0m Would you like to continue with the MongoDB upgrade? (y/N) ' yes_no
      case "$yes_no" in
         [Nn]*|"")
            echo -e "${YELLOW}#${RESET} Alrighty... cancelling the MongoDB Upgrade...\\n"
            sleep 3
            cancel_script
            break;;
         [Yy]*)
            echo -e "${GREEN}#${RESET} Alrighty... continuing the MongoDB Upgrade...\\n"
            sleep 3
            while read -r reverse_depends_package; do
              check_dpkg_lock
              echo -e "${GRAY_R}#${RESET} Removing package ${reverse_depends_package}..."
              if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' remove "${reverse_depends_package}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
                echo -e "${GREEN}#${RESET} Successfully removed ${reverse_depends_package}! \\n"
              else
                echo -e "${RED}#${RESET} Failed to remove ${reverse_depends_package}...\\n"
                check_dpkg_lock
                echo -e "${GRAY_R}#${RESET} Trying another method to get rid of ${reverse_depends_package}..."
                if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "${reverse_depends_package}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
                  echo -e "${GREEN}#${RESET} Successfully removed ${reverse_depends_package}! \\n"
                else
                  echo -e "${RED}#${RESET} Failed to force remove ${reverse_depends_package}...\\n"
                  abort_function_skip_reason="true"; abort_reason="Failed to remove ${reverse_depends_package}."; abort
                fi
              fi
            done < /tmp/EUS/mongodb/reverse_depends
            break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  else
    echo -e "${GREEN}#${RESET} Only UniFi Depends on MongoDB, we are good to go! \\n"
  fi
  # Add default repositories to the system.
  check_default_repositories
  #
  remove_older_mongodb_repositories
  if [[ "${glennr_compiled_mongod}" == 'true' && "${mongo_version_max}" == '80' ]]; then
    unset add_mongod_70_repo
    unset add_mongodb_70_repo
    add_mongod_80_repo="true"
    add_mongodb_80_repo="true"
    add_mongodb_repo
  elif [[ "${glennr_compiled_mongod}" == 'true' && "${mongo_version_max}" == '70' ]]; then
    unset add_mongod_80_repo
    unset add_mongodb_80_repo
    add_mongod_70_repo="true"
    add_mongodb_70_repo="true"
    add_mongodb_repo
  else
    libssl_installation_check
    if [[ "${mongo_version_max}" == '80' ]]; then
      unset add_mongodb_30_repo
      unset add_mongodb_32_repo
      unset add_mongodb_34_repo
      unset add_mongodb_36_repo
      unset add_mongodb_44_repo
      unset add_mongodb_50_repo
      unset add_mongodb_60_repo
      unset add_mongodb_70_repo
      add_mongodb_80_repo="true"
      add_mongodb_repo
    elif [[ "${mongo_version_max}" == '70' ]]; then
      unset add_mongodb_30_repo
      unset add_mongodb_32_repo
      unset add_mongodb_34_repo
      unset add_mongodb_36_repo
      unset add_mongodb_44_repo
      unset add_mongodb_50_repo
      unset add_mongodb_60_repo
      add_mongodb_70_repo="true"
      add_mongodb_repo
    elif [[ "${mongo_version_max}" == '44' ]]; then
      unset add_mongodb_30_repo
      unset add_mongodb_32_repo
      unset add_mongodb_34_repo
      unset add_mongodb_36_repo
      add_mongodb_44_repo="true"
      add_mongodb_repo
    elif [[ "${mongo_version_max}" == '36' ]]; then
      unset add_mongodb_30_repo
      unset add_mongodb_32_repo
      unset add_mongodb_34_repo
      unset add_mongodb_44_repo
      add_mongodb_36_repo="true"
      add_mongodb_repo
    fi
  fi
  jq '.scripts["'"$script_name"'"].tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [.scripts["'"$script_name"'"].tasks["mongodb-upgrade ('"${mongodb_upgrade_date}"')"][0] + {"add-mongodb-repo":"'"${mongodb_add_repo_variables_true_statements[*]}"'"}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  eus_database_move
  #
  "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print$2}' | grep "^unifi" | awk '{print $1}' &> /tmp/EUS/mongodb/unifi_package_list
  token="$("${mongocommand}" --quiet --port 27117 ace --eval 'db.setting.find({"key": "super_fwupdate"}).forEach(function(document){ print(document.x_sso_token) })' | grep -Eio "[0-9,a-z]{8}-[0-9,a-z]{4}-[0-9,a-z]{4}-[0-9,a-z]{4}-[0-9,a-z]{12}")"
  unifi_data_size="$("${mongocommand}" --quiet --port 27117 ace --eval "var stats = db.stats(); print(Math.floor(stats.dataSize / (1024 * 1024 * 1024)))" 2> /dev/null)"
  while IFS= read -r unifi_package; do
    echo -e "${GRAY_R}#${RESET} Stopping service ${unifi_package}..."
    if ! systemctl stop "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1; then
      abort_reason="Failed to stop service ${unifi_package}."
      abort
    fi
    systemctl kill --kill-who=all --signal=SIGTERM "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1 || true
    sleep 2
    if systemctl is-active --quiet "${unifi_package}"; then
      systemctl kill --kill-who=all --signal=SIGKILL "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1 || true
      sleep 1
    fi
    if systemctl is-active --quiet "${unifi_package}"; then
      abort_reason="Service ${unifi_package} is still active after stop/kill."
      abort
    fi
    echo -e "${GREEN}#${RESET} Successfully stopped service ${unifi_package}!\n"
  done < /tmp/EUS/mongodb/unifi_package_list
  # DB Dumping
  if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then
    start_unifi_database_task="export"
    start_unifi_database
    echo -e "${GRAY_R}#${RESET} Exporting the UniFi Network Application database to \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\"..."
    echo -e "\\n------- Dumping MongoDB in the ${mongodb_upgrade_from_version_with_dots} to ${mongo_version_max_with_dot} Upgrade Process ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-database-dump.log"
    eus_create_directories "unifi_db"
    # shellcheck disable=SC2086
    if mongodump --port 27117 ${gzip_mongodb_option} ${numparallelcollections_mongodb_option} --out "${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-dump.log"; then
      echo -e "${GREEN}#${RESET} Successfully exported the UniFi Network Application database to \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\"! \\n"
      shutdown_mongodb
    else
      dump_attempts="0"
      while [[ "${dump_attempts}" -le '3' ]]; do
        header_red
        echo -e "${RED}#${RESET} Failed to export the UniFi Network Application database... \\n"
        if [[ "${dump_attempts}" == '0' ]]; then
          attempt_message="second"
          short_attempt_message="2nd"
        elif [[ "${dump_attempts}" == '1' ]]; then
          attempt_message="third"
          short_attempt_message="3rd"
        elif [[ "${dump_attempts}" == '2' ]]; then
          attempt_message="fourth"
          short_attempt_message="4th"
        elif [[ "${dump_attempts}" == '3' ]]; then
          attempt_message="fifth"
          short_attempt_message="5th"
        fi
        mongo_wait_initilize="0"
        until "${mongocommand}" --port 27117 --eval "print(\"waited for connection\")" &>> "${eus_dir}/logs/mongodb-initialize-waiting.log"; do
          ((mongo_wait_initilize=mongo_wait_initilize+1))
          echo -ne "\\r${YELLOW}#${RESET} Waiting for MongoDB to initialize before starting the ${attempt_message} attempt... ${mongo_wait_initilize}/5"
          sleep 60
          if [[ "${mongo_wait_initilize}" -ge '5' ]]; then echo -e "${RED}#${RESET} MongoDB did not respond within the set time frame... Please reach out to Glenn R. \\n"; if [[ "${dump_attempts}" -ge '3' ]]; then abort_reason="MongoDB did not respond within the set time frame, and the variable dump_attempts is greater than 3 (${dump_attempts})"; abort_function_skip_reason="true"; abort; else echo ""; break; fi; fi
        done
        if [[ "${dump_attempts}" -ge '1' && "${repair_unifi_database_attempted}" != 'true' ]]; then repair_unifi_database; repair_unifi_database_attempted='true'; fi
        if [[ "${dump_attempts}" -ge '2' && "${migrate_unifi_database_without_stats_attempted}" != 'true' ]]; then
          migrate_unifi_database_without_stats_attempted='true'
          while true; do
            read -rp $'\033[39m#\033[0m Do you want to attempt to upgrade with only your Network Application Settings (all statistics data will be removed)? (y/N) ' yes_no
            case "$yes_no" in
               [Nn]*|"")
                  echo -e "${YELLOW}#${RESET} Alrighty... Proceeding with the regular attempt...\\n"
                  sleep 2
                  break;;
               [Yy]*)
                  echo -e "${YELLOW}#${RESET} Cool, attempting the migration without your Network Application statistics...\\n"
                  migrate_unifi_database_without_stats="true"
                  migrate_unifi_database_without_stats_message_1=", without statistics"
                  break;;
               *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
            esac
          done
        fi
        echo -e "${GRAY_R}#${RESET} Trying to export the UniFi Network Application database to \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" for the ${attempt_message} time..."
        echo -e "\\n------- Dumping MongoDB in the ${mongodb_upgrade_from_version_with_dots} to ${mongo_version_max_with_dot} Upgrade Process (${short_attempt_message} run${migrate_unifi_database_without_stats_message_1}) ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-database-dump.log"
        sleep 2
        # shellcheck disable=SC2086
        if [[ "${migrate_unifi_database_without_stats}" == 'true' ]]; then
          while read -r migrate_unifi_database_without_stats_database; do
            if [[ "${migrate_unifi_database_without_stats_database}" == 'ace_stat' ]]; then continue; fi
            if mongodump --port 27117 ${gzip_mongodb_option} ${numparallelcollections_mongodb_option} --db "${migrate_unifi_database_without_stats_database}" --out "${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-dump.log"; then
              echo -e "${GREEN}#${RESET} Successfully exported database ${migrate_unifi_database_without_stats_database} from the UniFi Network Application database to \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" in the ${attempt_message} run! \\n"
            else
              echo -e "${RED}#${RESET} Failed to export database ${migrate_unifi_database_without_stats_database} from the UniFi Network Application database in the ${attempt_message} run... \\n"
              migrate_unifi_database_without_stats_failure="true"
            fi
            sleep 2
          done < <("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.adminCommand('listDatabases'))" | jq -r '.databases[].name')
          if [[ "${migrate_unifi_database_without_stats_failure}" != 'true' ]]; then
            shutdown_mongodb
            break
          fi
        else
          if mongodump --port 27117 ${gzip_mongodb_option} ${numparallelcollections_mongodb_option} --out "${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-dump.log"; then
            echo -e "${GREEN}#${RESET} Successfully exported the UniFi Network Application database to \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" in the ${attempt_message} run! \\n"
            shutdown_mongodb
            break
          else
            echo -e "${RED}#${RESET} Failed to export the UniFi Network Application database in the ${attempt_message} run... \\n"
            sleep 5
          fi
        fi
        if [[ "${dump_attempts}" -ge '3' ]]; then shutdown_mongodb; abort_reason="Failed to export the MongoDB, and variable dump_attempts is great than 3 (${dump_attempts})"; abort_function_skip_reason="true"; abort; fi
        ((dump_attempts=dump_attempts+1))
      done
    fi
  fi
  # Moving old DB to different place
  if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} Moving \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}\"..."
    if mv "${unifi_database_location}/" "${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-move.log"; then
      echo -e "${GREEN}#${RESET} Successfully moved \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}\"! \\n"
      unifi_database_move_sucess="true"
    else
      echo -e "${RED}#${RESET} Failed to move \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}\"..."; abort_reason="Failed to move ${unifi_database_location} to ${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}."; abort_function_skip_reason="true"; abort
    fi
  fi
  # Selecting MongoDB Packages to install/upgrade/purge
  if [[ -s "/tmp/EUS/mongodb/purge_packages_list" ]]; then rm --force /tmp/EUS/mongodb/purge_packages_list &> /dev/null; fi
  "$(which dpkg)" -l | grep "mongodb-org\\|mongodb-server\\|mongodb-clients\\|mongo-tools\\|mongodb-mongosh\\|mongosh\\|mongodb-10gen\\|mongod-armv8\\|mongod-amd64" | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | awk '{print $2}' &> /tmp/EUS/mongodb/packages_list
  cp /tmp/EUS/mongodb/packages_list /tmp/EUS/mongodb/original_packages_list &> /dev/null
  if grep -siq "mongodb-org$" /tmp/EUS/mongodb/packages_list; then sed -i '/mongodb-org$/d' /tmp/EUS/mongodb/packages_list; echo "mongodb-org" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongodb-server-core" /tmp/EUS/mongodb/packages_list; then sed -i 's/mongodb-server-core$/mongodb-org-server/g' /tmp/EUS/mongodb/packages_list; echo "mongodb-server-core" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongodb-server" /tmp/EUS/mongodb/packages_list; then if ! grep -siq "mongodb-org-server" /tmp/EUS/mongodb/packages_list; then sed -i 's/mongodb-server/mongodb-org-server/g' /tmp/EUS/mongodb/packages_list; else sed -i '/mongodb-server/d' /tmp/EUS/mongodb/packages_list; fi; echo "mongodb-server" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongodb-clients" /tmp/EUS/mongodb/packages_list; then sed -i 's/mongodb-clients$/mongodb-org-shell/g' /tmp/EUS/mongodb/packages_list; echo "mongodb-clients" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongo-tools" /tmp/EUS/mongodb/packages_list; then sed -i 's/mongo-tools$/mongodb-org-tools/g' /tmp/EUS/mongodb/packages_list; echo "mongo-tools" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongodb-10gen" /tmp/EUS/mongodb/packages_list; then sed -i 's/mongodb-10gen$/mongodb-org-server/g' /tmp/EUS/mongodb/packages_list; echo "mongodb-10gen" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "mongodb-mongosh$" /tmp/EUS/mongodb/packages_list; then echo "mongodb-mongosh" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if grep -siq "^mongosh$" /tmp/EUS/mongodb/packages_list; then echo "mongosh" &>> /tmp/EUS/mongodb/purge_packages_list; fi
  if ! grep -siq "mongodb-org-tools" /tmp/EUS/mongodb/packages_list; then echo "mongodb-org-tools" &>> /tmp/EUS/mongodb/packages_list; fi
  if ! grep -siq "mongodb-org-shell" /tmp/EUS/mongodb/packages_list; then echo "mongodb-org-shell" &>> /tmp/EUS/mongodb/packages_list; fi
  cp /tmp/EUS/mongodb/packages_list /tmp/EUS/mongodb/packages_list.tmp &> /dev/null
  while read -r installed_mongodb_package; do
    if ! apt-cache policy "^${installed_mongodb_package}$" | grep -ioq "${install_mongodb_version}"; then
      echo "${installed_mongodb_package}" &>> /tmp/EUS/mongodb/purge_packages_list
      sed -i "/^${installed_mongodb_package}$/d" /tmp/EUS/mongodb/packages_list
    fi
  done < "/tmp/EUS/mongodb/packages_list.tmp"
  rm --force "/tmp/EUS/mongodb/packages_list.tmp" &> /dev/null
  if [[ "${glennr_compiled_mongod}" == 'true' ]]; then
    cp /tmp/EUS/mongodb/packages_list /tmp/EUS/mongodb/before_glennr_compiled_mongod_packages_list &> /dev/null
    if grep -siq "mongodb-org-server" /tmp/EUS/mongodb/packages_list; then sed -i "s/mongodb-org-server/${gr_mongod_name}/g" /tmp/EUS/mongodb/packages_list; echo "mongodb-org-server" &>> /tmp/EUS/mongodb/purge_packages_list; else echo "${gr_mongod_name}" &>> /tmp/EUS/mongodb/packages_list; fi
  else
    if grep -siq "${gr_mongod_name}" /tmp/EUS/mongodb/packages_list; then sed -i "s/${gr_mongod_name}/mongodb-org-server/g" /tmp/EUS/mongodb/packages_list; echo "${gr_mongod_name}" &>> /tmp/EUS/mongodb/purge_packages_list; else echo "mongodb-org-server" &>> /tmp/EUS/mongodb/packages_list; fi
  fi
  check_dpkg_lock
  if [[ -e "/tmp/EUS/mongodb/unhold" ]]; then rm --force "/tmp/EUS/mongodb/unhold"; fi
  while read -r mongodb_package; do
    if apt-mark unhold "${mongodb_package}" &>> "${eus_dir}/logs/package-unhold.log"; then unhold_packages="true"; echo "${mongodb_package}" &>> /tmp/EUS/mongodb/unhold; fi
  done < <(dpkg --get-selections | grep hold | grep -i "mongo" | awk '{print $1}')
  # re-order mongodb-server and mongodb-server-core.
  awk '{ if ($0 == "mongodb-server") { server_found = 1; } else if ($0 == "mongodb-server-core") { core_found = 1; } if (!found_both) { original[NR] = $0; } } END { if (server_found && core_found) { found_both = 1; printed_server = 0; printed_core = 0; for (i = 1; i <= NR; i++) { if (original[i] == "mongodb-server" && !printed_server) { printed_server = 1; continue; } else if (original[i] == "mongodb-server-core" && !printed_core) { printed_core = 1; print "mongodb-server"; } print original[i]; } } else { for (i = 1; i <= NR; i++) { print original[i]; } } }' /tmp/EUS/mongodb/purge_packages_list &> /tmp/EUS/mongodb/purge_packages_list.tmp && mv /tmp/EUS/mongodb/purge_packages_list.tmp /tmp/EUS/mongodb/purge_packages_list
  #
  if [[ -s "/tmp/EUS/mongodb/purge_packages_list" ]]; then
    mongodb_upgrade_mongodb_org_message="Installing"
    mongodb_upgrade_mongodb_org_message_2="installed"
    mongodb_upgrade_mongodb_org_message_3="install"
    first_digit_current_unifi="$(echo "${unifi}" | cut -d'.' -f1)"
    second_digit_current_unifi="$(echo "${unifi}" | cut -d'.' -f2)"
    third_digit_current_unifi="$(echo "${unifi}" | cut -d'.' -f3)"
    echo -e "${GRAY_R}#${RESET} Locating a download URL for UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}..."
    if [[ -n "${token}" ]]; then
	  unifi_deb_dl="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" --header 'Authorization: Bearer token:'"${token}"'' 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      if [[ -z "${unifi_deb_dl}" ]]; then unifi_deb_dl="$(curl "${curl_argument[@]}" --location --request GET "http://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" --header 'Authorization: Bearer token:'"${token}"'' 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"; fi
	  unifi_deb_md5="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" --header 'Authorization: Bearer token:'"${token}"'' 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].md5" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
	  if [[ -z "${unifi_deb_md5}" ]]; then unifi_deb_md5="$(curl "${curl_argument[@]}" --location --request GET "http://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" --header 'Authorization: Bearer token:'"${token}"'' 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].md5" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"; fi
    else
      unifi_deb_dl="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      if [[ -z "${unifi_deb_dl}" ]]; then unifi_deb_dl="$(curl "${curl_argument[@]}" --location --request GET "http://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"; fi
      unifi_deb_md5="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].md5" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      if [[ -z "${unifi_deb_md5}" ]]; then unifi_deb_md5="$(curl "${curl_argument[@]}" --location --request GET "http://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${first_digit_current_unifi}&filter=eq~~version_minor~~${second_digit_current_unifi}&filter=eq~~version_patch~~${third_digit_current_unifi}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].md5" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"; fi
    fi
    if [[ "$(curl "${curl_argument[@]}" https://api.glennr.nl/api/application-release?status 2> /dev/null | jq -r '.[]' 2> /dev/null)" == "OK" ]]; then
      if [[ -z "${unifi_deb_dl}" ]]; then
        unifi_deb_dl="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}${unifi_core_glennr_api}" | jq -r '.download_link' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
        unifi_deb_md5="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}${unifi_core_glennr_api}" | jq -r '.md5sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
      unifi_deb_gr_dl="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}&server=archive${unifi_core_glennr_api}" | jq -r '.download_link' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    fi
    if [[ -z "${unifi_deb_dl}" ]]; then
      unifi_deb_dl_failed="true"
      echo -e "${RED}#${RESET} Failed to locate a download URL for UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}... \\n"
      while true; do
        read -rp $'\033[39m#\033[0m Would you like to provide a link to download UniFi Network Application version '"${first_digit_current_unifi}"'.'"${second_digit_current_unifi}"'.'"${third_digit_current_unifi}"'? (Y/n) ' yes_no
        case "$yes_no" in
           [Nn]*)
              abort_reason="Failed to locate a download URL for UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}."; abort_function_skip_reason="true"; abort
              break;;
           [Yy]*|"")
              custom_url_question
              if [[ -n "${unifi_deb_dl}" ]]; then echo -e "${GREEN}#${RESET} Awesome! We can download UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi} from the URL you specified! \\n"; fi
              break;;
           *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    else
      echo -e "${GREEN}#${RESET} Successfully located a download URL for UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}! \\n"
    fi
    echo -e "${GRAY_R}#${RESET} Downloading UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}..."
    if [[ -n "${unifi_deb_gr_dl}" ]]; then unifi_deb_dl_urls=("${unifi_deb_dl}" "${unifi_deb_gr_dl}"); else unifi_deb_dl_urls=("${unifi_deb_dl}"); fi
    for unifi_deb_dl in "${unifi_deb_dl_urls[@]}"; do
      eus_tmp_deb_name="unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}"
      eus_tmp_deb_var="unifi_temp"
      eus_tmp_directory_check
      echo -e "$(date +%F-%T.%6N) | Downloading ${unifi_deb_dl} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_download.log"
      if curl "${nos_curl_argument[@]}" --output "$unifi_temp" "${unifi_deb_dl}" &>> "${eus_dir}/logs/unifi_mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_download.log"; then
        if [[ "$(md5sum "${unifi_temp}" | awk '{print $1}')" == "${unifi_deb_md5}" ]]; then
          echo -e "${GREEN}#${RESET} Successfully downloaded UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}! \\n"; unifi_downloaded="true"; break
        else
          continue
        fi
      fi
    done
    if [[ "${unifi_downloaded}" == "true" ]]; then
      unset unifi_downloaded
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Removing the UniFi Network Application..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' remove unifi &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
        echo -e "${GREEN}#${RESET} Successfully removed the UniFi Network Application! \\n"
        mongodb_upgrade_unifi_remove="true"
      else
        if "$(which dpkg)" --remove --force-remove-reinstreq unifi &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully removed the UniFi Network Application! \\n"
          mongodb_upgrade_unifi_remove="true"
        else
          abort_reason="Failed to remove the UniFi Network Application."
          abort
        fi
      fi
    else
      abort_reason="Failed to download UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}."
      abort
    fi
    while read -r mongodb_package_to_upgrade; do
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Purging package ${mongodb_package_to_upgrade}..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "${mongodb_package_to_upgrade}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
        echo -e "${GREEN}#${RESET} Successfully purged ${mongodb_package_to_upgrade}! \\n"
        if [[ "${glennr_compiled_mongod}" == 'true' && "${mongodb_package_to_upgrade}" == 'mongodb-org-server' ]]; then glennr_compiled_mongod_purged_server="true"; glennr_compiled_mongod_purged_server_import="true"; fi
      else
        echo -e "${RED}#${RESET} Failed to purge ${mongodb_package_to_upgrade}... \\n"
        if [[ -e "/var/lib/dpkg/info/${mongodb_package_to_upgrade}.prerm" ]]; then eus_create_directories "dpkg"; mv "/var/lib/dpkg/info/${mongodb_package_to_upgrade}.prerm" "${eus_dir}/dpkg/${mongodb_package_to_upgrade}.prerm-${mongodb_upgrade_date}"; fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Trying another method to get rid of ${mongodb_package_to_upgrade}..."
        if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "${mongodb_package_to_upgrade}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully removed ${mongodb_package_to_upgrade}! \\n"
          mongodb_upgrade_unifi_remove="true"
        else
          echo -e "${RED}#${RESET} Failed to force remove ${mongodb_package_to_upgrade}...\\n"
          abort_function_skip_reason="true"; abort_reason="Failed to purge ${mongodb_package_to_upgrade}."; abort
        fi
      fi
    done < /tmp/EUS/mongodb/purge_packages_list
  fi
  # Purge MongoDB packages if needed
  if "$(which dpkg)" -l mongodb-org 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then echo "mongodb-org" &>> /tmp/EUS/mongodb/purge_packages_list_2; fi
  if [[ "${mongodb_upgrade_without_export_import}" == 'true' ]]; then if "$(which dpkg)" -l mongodb-org-tools 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then echo "mongodb-org-tools" &>> /tmp/EUS/mongodb/purge_packages_list_2; fi; fi
  if [[ -s "/tmp/EUS/mongodb/purge_packages_list_2" ]]; then
    while read -r mongodb_package_to_upgrade; do
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Purging package ${mongodb_package_to_upgrade}..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' purge "${mongodb_package_to_upgrade}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
        echo -e "${GREEN}#${RESET} Successfully purged ${mongodb_package_to_upgrade}! \\n"
      else
        echo -e "${RED}#${RESET} Failed to purge ${mongodb_package_to_upgrade}...\\n"
        if [[ -e "/var/lib/dpkg/info/${mongodb_package_to_upgrade}.prerm" ]]; then eus_create_directories "dpkg"; mv "/var/lib/dpkg/info/${mongodb_package_to_upgrade}.prerm" "${eus_dir}/dpkg/${mongodb_package_to_upgrade}.prerm-${mongodb_upgrade_date}"; fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Trying another method to get rid of ${mongodb_package_to_upgrade}..."
        if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" --remove --force-remove-reinstreq "${mongodb_package_to_upgrade}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully removed ${mongodb_package_to_upgrade}! \\n"
          mongodb_upgrade_unifi_remove="true"
        else
          echo -e "${RED}#${RESET} Failed to force remove ${mongodb_package_to_upgrade}...\\n"
          abort_function_skip_reason="true"; abort_reason="Failed to purge ${mongodb_package_to_upgrade}."; abort
        fi
      fi
    done < /tmp/EUS/mongodb/purge_packages_list_2
  fi
  # Remove old MongoDB Packages cache
  while read -r apt_cache; do
    if [[ "${apt_cache_archive_message}" != 'true' ]]; then echo -e "${GRAY_R}#${RESET} Removing apt cache archives..."; apt_cache_archive_message="true"; fi
    if rm --force "${apt_cache}" &> /dev/null; then if [[ "${apt_cache_archive_success_message}" != 'true' ]]; then echo -e "${GREEN}#${RESET} Successfully removed apt cache archives! \\n"; apt_cache_archive_success_message="true"; fi; fi
  done < <(find /var/cache/apt/archives/ -name "*mongo*" -type f)
  check_unmet_dependencies
  # Install Glenn R. mongod dependencies
  if grep -siq "${gr_mongod_name}" /tmp/EUS/mongodb/packages_list; then
    check_default_repositories
    if [[ "$(find /etc/apt/ -type f \( -name "*.sources" -o -name "*.list" \) -exec grep -lE 'raspbian.|raspberrypi.' {} + | wc -l)" -ge "1" ]]; then
      if [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye) ]]; then
        repo_codename="bookworm"
        use_raspberrypi_repo="true"
        get_repo_url
        repo_component="main"
        add_repositories
        run_apt_get_update_with_sha1_fallback
      fi
    fi
    list_of_glennr_mongod_dependencies="$(apt-cache depends "${gr_mongod_name}" | tr '[:upper:]' '[:lower:]' | grep -i depends | awk '!a[$0]++' | sed -e 's/|//g' -e 's/ //g' -e 's/<//g' -e 's/>//g' -e 's/depends://g' | sort -V | awk '!/^gcc/ || !f++')"
    glennr_mongod_dependency_version="$(echo "${list_of_glennr_mongod_dependencies}" | grep -Eio "gcc-[0-9]{1,2}-base" | sed -e 's/gcc-//g' -e 's/-base//g')"
    while read -r glennr_mongod_dependency; do
      if [[ "${glennr_mongod_dependency}" =~ (libssl1.0.0|libssl1.1|libssl3) ]]; then
        mongodb_package_libssl="${gr_mongod_name}"
        mongodb_package_version_libssl="${install_mongod_version}"
        libssl_installation_check
        continue
      fi
      if [[ "${glennr_mongod_dependency}" =~ (libc6) ]]; then
        glennr_mongod_libc6_required_version="$(apt-cache show "${gr_mongod_name}${install_mongod_version_with_equality_sign}" | grep -i "libc6" | grep -oP "libc6 \(>= \K[0-9\.]+")"
        installed_libc_version="$(dpkg-query -W -f='${Version}' libc6 2> /dev/null)"
        if dpkg --compare-versions "${installed_libc_version}" lt "${glennr_mongod_libc6_required_version}"; then
          if [[ "${os_codename}" =~ (trusty|utopic|vivid|wily|yakkety|zesty|artful|qiana|rebecca|rafaela|rosa|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish|jammy) ]]; then
            if [[ "${architecture}" =~ (amd64|i386) ]]; then
              repo_url="${http_or_https}://security.ubuntu.com/ubuntu"
              repo_codename_argument="-security"
              repo_component="main"
            else
              repo_url="${http_or_https}://ports.ubuntu.com"
              repo_codename_argument="-security"
              repo_component="main universe"
            fi
            repo_codename="noble"
          elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye) ]]; then
            repo_codename="bookworm"
            get_repo_url
            repo_component="main"
          fi
          add_repositories
          run_apt_get_update_with_sha1_fallback
        fi
      fi
      if "$(which dpkg)" -l mongodb-mongosh-shared-openssl11 "${glennr_mongod_dependency}" 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
        glennr_mongod_dependency_version_current="$(dpkg-query --showformat='${Version}' --show "${glennr_mongod_dependency}" | awk -F'[-.]' '{print $1}')"
      else
        glennr_mongod_dependency_version_current="0"
      fi
      if [[ "${glennr_mongod_dependency_version_current}" -lt "${glennr_mongod_dependency_version}" ]]; then
        if ! apt-cache policy "${glennr_mongod_dependency}" | tr '[:upper:]' '[:lower:]' | sed '1,/version table/d' | sed -e 's/500//g' -e 's/100//g' -e '/http/d' -e '/var/d' -e 's/*//g' -e 's/ //g' | grep -iq "^${glennr_mongod_dependency_version}"; then
          if [[ "${os_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish) ]]; then
            repo_codename="jammy"
            repo_component="main"
            get_repo_url
            add_repositories
            repo_codename="jammy"
            repo_component="universe"
            get_repo_url
          elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye) ]]; then
            repo_codename="bookworm"
            repo_component="main"
            get_repo_url
          elif [[ "${os_id}" == "ubuntu" ]]; then
            repo_component="main"
            add_repositories
            repo_component="universe"
          else
            repo_component="main"
          fi
          add_repositories
          if [[ "${os_codename}" =~ (precise|trusty|utopic|vivid|wily|yakkety|zesty|artful|xenial|bionic|cosmic|disco|eoan|focal|groovy|hirsute|impish) ]]; then
            repo_codename="jammy"
            get_repo_url
            repo_component="universe"
          elif [[ "${os_codename}" =~ (wheezy|jessie|stretch|buster|bullseye) ]]; then
            repo_codename="bookworm"
            get_repo_url
            repo_component="main"
            add_repositories
            repo_component="contrib"
          elif [[ "${os_id}" == "ubuntu" ]]; then
            repo_component="main"
            add_repositories
            repo_component="universe"
          else
            repo_component="main"
          fi
          add_repositories
          run_apt_get_update_with_sha1_fallback
        fi
        glennr_mongod_dependency_install_version="$(apt-cache policy "${glennr_mongod_dependency}" | tr '[:upper:]' '[:lower:]' | sed '1,/version table/d' | sed -e 's/500//g' -e 's/100//g' -e '/http/d' -e '/var/d' -e 's/*//g' -e 's/ //g' | grep -i "^${glennr_mongod_dependency_version}" | head -n1)"
        if [[ -z "${glennr_mongod_dependency_install_version}" ]]; then
          echo -e "${RED}#${RESET} Failed to locate required version for ${glennr_mongod_dependency}...\\n"
        fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} Installing ${glennr_mongod_dependency}..."
        if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${glennr_mongod_dependency}"="${glennr_mongod_dependency_install_version}" &>> "${eus_dir}/logs/${gr_mongod_name}-dependencies.log"; then
          check_dpkg_lock
          if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${glennr_mongod_dependency}" &>> "${eus_dir}/logs/${gr_mongod_name}-dependencies.log"; then
            check_unmet_dependencies
            broken_packages_check
            attempt_recover_broken_packages
            add_apt_option_no_install_recommends="true"; get_apt_options
            check_dpkg_lock
            if ! "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${glennr_mongod_dependency}" &>> "${eus_dir}/logs/${gr_mongod_name}-dependencies.log"; then
              abort_reason="Failed to install ${glennr_mongod_dependency}."
              abort
            else
              echo -e "${GREEN}#${RESET} Successfully installed ${glennr_mongod_dependency}! \\n" && sleep 2
            fi
            get_apt_options
          else
            echo -e "${GREEN}#${RESET} Successfully installed ${glennr_mongod_dependency}! \\n" && sleep 2
          fi
        else
          echo -e "${GREEN}#${RESET} Successfully installed ${glennr_mongod_dependency}! \\n" && sleep 2
        fi
      fi
    done < <(echo "${list_of_glennr_mongod_dependencies}")
  fi
  # Install/Upgrade MongoDB
  while read -r mongodb_package; do
    echo -e "${GRAY_R}#${RESET} ${mongodb_upgrade_mongodb_org_message} ${mongodb_package}..."
    if [[ "${mongodb_package}" == "${gr_mongod_name}" ]]; then install_mongodb_version_with_equality_sign_tmp="${install_mongodb_version_with_equality_sign}"; install_mongodb_version_with_equality_sign="${install_mongod_version_with_equality_sign}"; elif [[ -n "${install_mongodb_version_with_equality_sign_tmp}" ]]; then install_mongodb_version_with_equality_sign="${install_mongodb_version_with_equality_sign_tmp}"; fi
    mongodb_package_libssl="${mongodb_package}"
    mongodb_package_version_libssl="${install_mongodb_version}"
    libssl_installation_check
    check_dpkg_lock
    if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${install_mongodb_version_with_equality_sign}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
      echo -e "${GREEN}#${RESET} Successfully ${mongodb_upgrade_mongodb_org_message_2} ${mongodb_package}! \\n"
    else
      if tail -n20 "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log" | grep -iq "uses unknown compression for member .*zst"; then
        echo -e "${RED}#${RESET} Failed to ${mongodb_upgrade_mongodb_org_message_3} ${mongodb_package}...\\n"
        repackage_deb_name="${mongodb_package}"
        repackage_deb_version="${install_mongodb_version_with_equality_sign}"
        repackage_deb_file
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} ${mongodb_upgrade_mongodb_org_message} ${mongodb_package}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${repackage_deb_file_location}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully ${mongodb_upgrade_mongodb_org_message_2} ${mongodb_package}! \\n"
        else
          abort_reason="Failed to ${mongodb_upgrade_mongodb_org_message_3} ${mongodb_package}."
          mongodb_upgrade_pre_import_failure="true"; abort
        fi
      elif tail -n20 "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log" | grep -iq "pre-removal script"; then
        echo -e "${RED}#${RESET} Failed to ${mongodb_upgrade_mongodb_org_message_3} ${mongodb_package}...\\n"
        if [[ -e "/var/lib/dpkg/info/${mongodb_package}.prerm" ]]; then eus_create_directories "dpkg"; mv "/var/lib/dpkg/info/${mongodb_package}.prerm" "${eus_dir}/dpkg/${mongodb_package}.prerm-${mongodb_upgrade_date}"; fi
        check_dpkg_lock
        echo -e "${GRAY_R}#${RESET} ${mongodb_upgrade_mongodb_org_message} ${mongodb_package}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${install_mongodb_version_with_equality_sign}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully ${mongodb_upgrade_mongodb_org_message_2} ${mongodb_package}! \\n"
        else
          abort_reason="Failed to ${mongodb_upgrade_mongodb_org_message_3} ${mongodb_package}."
          mongodb_upgrade_pre_import_failure="true"; abort
        fi
      else
        check_unmet_dependencies
        broken_packages_check
        attempt_recover_broken_packages
        add_apt_option_no_install_recommends="true"; get_apt_options
        check_dpkg_lock
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_package}${install_mongodb_version_with_equality_sign}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully ${mongodb_upgrade_mongodb_org_message_2} ${mongodb_package}! \\n"
        else
          abort_reason="Failed to ${mongodb_upgrade_mongodb_org_message_3} ${mongodb_package}."
          mongodb_upgrade_pre_import_failure="true"; abort
        fi
        get_apt_options
      fi
    fi
    if [[ "${mongo_version_locked}" == "4.4.18" ]]; then
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Preventing ${mongodb_package} from upgrading..."
      if echo "${mongodb_package} hold" | "$(which dpkg)" --set-selections &>> "${eus_dir}/logs/package-hold.log"; then
        echo -e "${GREEN}#${RESET} Successfully prevented ${mongodb_package} from upgrading! \\n"
      else
        echo -e "${RED}#${RESET} Failed to prevent ${mongodb_package} from upgrading...\\n"
      fi
    fi
  done < /tmp/EUS/mongodb/packages_list
  if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -iq "${gr_mongod_name}"; then prevent_mongodb_org_server_install; fi
  if [[ "${mongo_version_max}" -ge '70' ]]; then
    if ! "$(which dpkg)" -l mongodb-mongosh-shared-openssl11 mongodb-mongosh-shared-openssl3 mongodb-mongosh mongosh 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
      if "$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -iq "${gr_mongod_name}"; then
        mongodb_mongosh_libssl_version="$(apt-cache depends "${gr_mongod_name}${install_mongod_version_with_equality_sign}" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
        if [[ -z "${mongodb_mongosh_libssl_version}" ]]; then
          mongodb_mongosh_libssl_version="$(apt-cache depends "${gr_mongod_name}" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
        fi
      else
        mongodb_mongosh_libssl_version="$(apt-cache depends "mongodb-org-server${install_mongodb_version_with_equality_sign}" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
        if [[ -z "${mongodb_mongosh_libssl_version}" ]]; then
          mongodb_mongosh_libssl_version="$(apt-cache depends "mongodb-org-server" | sed -e 's/>//g' -e 's/<//g' | grep -io "libssl1.1$\\|libssl3$")"
        fi
      fi
      if [[ "${mongodb_mongosh_libssl_version}" == 'libssl3' ]]; then
        mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl3"
      elif [[ "${mongodb_mongosh_libssl_version}" == 'libssl1.1' ]]; then
        mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl11"
      elif "$(which dpkg)" -l libssl3t64 libssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
        mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl3"
      else
        mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl11"
      fi
      if [[ "${mongodb_mongosh_install_package_name}" == "mongodb-mongosh-shared-openssl11" ]]; then
        if ! "$(which dpkg)" -l libssl1.1 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui" && "$(which dpkg)" -l libssl3t64 libssl3 2> /dev/null | awk '{print $1}' | grep -iq "^ii\\|^hi\\|^ri\\|^pi\\|^ui"; then
          mongodb_mongosh_install_package_name="mongodb-mongosh-shared-openssl3"
        fi
      fi
      check_dpkg_lock
      echo -e "${GRAY_R}#${RESET} Installing ${mongodb_mongosh_install_package_name}..."
      if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_mongosh_install_package_name}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
        echo -e "${GREEN}#${RESET} Successfully installed ${mongodb_mongosh_install_package_name}! \\n"
        if [[ "$(apt-cache policy "${mongodb_mongosh_libssl_version}" | tr '[:upper:]' '[:lower:]' | grep "installed:" | cut -d':' -f2 | sed 's/ //g')" != "$(apt-cache policy "${mongodb_mongosh_libssl_version}" | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed 's/ //g')" ]]; then
          echo -e "${GRAY_R}#${RESET} Updating ${mongodb_mongosh_libssl_version}..."
          check_dpkg_lock
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' --only-upgrade install "${mongodb_mongosh_libssl_version}" &>> "${eus_dir}/logs/libssl.log"; then
            echo -e "${GREEN}#${RESET} Successfully updated ${mongodb_mongosh_libssl_version}! \\n"
          else
            echo -e "${RED}#${RESET} Failed to update ${mongodb_mongosh_libssl_version}...\\n"
          fi
        fi
      else
        check_unmet_dependencies
        broken_packages_check
        attempt_recover_broken_packages
        add_apt_option_no_install_recommends="true"; get_apt_options
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${mongodb_mongosh_install_package_name}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
          echo -e "${GREEN}#${RESET} Successfully installed ${mongodb_mongosh_install_package_name}! \\n"
          if [[ "$(apt-cache policy "${mongodb_mongosh_libssl_version}" | tr '[:upper:]' '[:lower:]' | grep "installed:" | cut -d':' -f2 | sed 's/ //g')" != "$(apt-cache policy "${mongodb_mongosh_libssl_version}" | tr '[:upper:]' '[:lower:]' | grep "candidate:" | cut -d':' -f2 | sed 's/ //g')" ]]; then
            echo -e "${GRAY_R}#${RESET} Updating ${mongodb_mongosh_libssl_version}..."
            check_dpkg_lock
            if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' --only-upgrade install "${mongodb_mongosh_libssl_version}" &>> "${eus_dir}/logs/libssl.log"; then
              echo -e "${GREEN}#${RESET} Successfully updated ${mongodb_mongosh_libssl_version}! \\n"
            else
              echo -e "${RED}#${RESET} eus_database_moveFailed to update ${mongodb_mongosh_libssl_version}...\\n"
            fi
          fi
          get_apt_options
        else
          abort_reason="Failed to install ${mongodb_mongosh_install_package_name}."
          unifi_database_move_sucess="true"; mongodb_upgrade_pre_import_failure="true"
          abort
        fi
      fi
    fi
  fi
  unset unifi_database_move_sucess
  if ! [[ -d "${unifi_database_location}" ]]; then if mkdir -p "${unifi_database_location}" &> /dev/null; then chown -R unifi:unifi "${unifi_database_location}"; else header_red; abort_reason="Failed to create required UniFi DB directory."; abort; fi; fi
  if [[ "${mongodb_upgrade_unifi_remove}" == 'true' ]]; then
    unifi_required_packages
    java_required_variables
    unifi_deb_package_modification
    ignore_unifi_package_dependencies
    java_home_check
    check_dpkg_lock
    echo -e "${GRAY_R}#${RESET} Installing UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}..."
    # shellcheck disable=SC2086
    if DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i ${dpkg_ignore_depends_flag} "${unifi_temp}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}.log"; then
      echo -e "${GREEN}#${RESET} Successfully installed UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}! \\n"
      rm --force "${unifi_temp}" &>> /dev/null
      unset mongodb_upgrade_unifi_remove
    else
      abort_reason="Failed to install UniFi Network Application version ${first_digit_current_unifi}.${second_digit_current_unifi}.${third_digit_current_unifi}."
      unifi_database_move_sucess="true"; mongodb_upgrade_pre_import_failure="true"
      abort
    fi
    if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then
      while IFS= read -r unifi_package; do
        echo -e "${GRAY_R}#${RESET} Stopping service ${unifi_package}..."
        if ! systemctl stop "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1; then
          abort_reason="Failed to stop service ${unifi_package}."
          abort
        fi
        systemctl kill --kill-who=all --signal=SIGTERM "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1 || true
        sleep 2
        if systemctl is-active --quiet "${unifi_package}"; then
          systemctl kill --kill-who=all --signal=SIGKILL "${unifi_package}" >> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log" 2>&1 || true
          sleep 1
        fi
        if systemctl is-active --quiet "${unifi_package}"; then
          abort_reason="Failed to fully stop service ${unifi_package}."
          abort
        fi
        echo -e "${GREEN}#${RESET} Successfully stopped service ${unifi_package}!\n"
      done < /tmp/EUS/mongodb/unifi_package_list
      if [[ -d "${unifi_database_location}" ]]; then
        echo -e "${GRAY_R}#${RESET} Moving \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-reinstall\"..."
        eus_create_directories "unifi_db"
        if mv "${unifi_database_location}/" "${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-reinstall" &>> "${eus_dir}/logs/unifi-database-move.log"; then
          echo -e "${GREEN}#${RESET} Successfully moved \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-reinstall\"! \\n"
        else
          echo -e "${RED}#${RESET} Failed to move \"${unifi_database_location}/\" to \"${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-reinstall\"..."; abort_reason="Failed to move ${unifi_database_location}/ to ${unifi_db_eus_dir}/unifi_db/db-backup-${mongodb_upgrade_date}-post-reinstall."; abort_function_skip_reason="true"; abort
        fi
      fi
    fi
  fi
  mongo_command
  if ! [[ -d "${unifi_database_location}" ]]; then
    if ! install -d -m 0755 -o "${unifi_database_location_user}" -g "${unifi_database_location_group}" "${unifi_database_location}"; then
      if ! (mkdir -p "${unifi_database_location}" && chown -R "${unifi_database_location_user}":"${unifi_database_location_group}" "${unifi_database_location}"); then
        abort_reason="Failed to create the missing UniFi Database directory."; abort
      fi
    fi
  fi
  # Restore UniFi Network Application database
  if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then
    start_unifi_database_task="import"
    start_unifi_database
    echo -e "${GRAY_R}#${RESET} Importing \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" into the UniFi Network Application database..."
    echo -e "\\n------- Restoring MongoDB in the ${mongodb_upgrade_from_version_with_dots} to ${mongo_version_max_with_dot} Upgrade Process ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-database-import.log"
    # shellcheck disable=SC2086
    if mongorestore --port 27117 ${gzip_mongodb_option} ${numparallelcollections_mongodb_option} --drop "${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-import.log"; then
      echo -e "${GREEN}#${RESET} Successfully imported \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" into the UniFi Network Application database! \\n"
      shutdown_mongodb
    else
      restore_attempts="0"
      while [[ "${restore_attempts}" -le '3' ]]; do
        header_red
        echo -e "${RED}#${RESET} Failed to import data to the UniFi Network Application database... \\n"
        if [[ "${restore_attempts}" == '0' ]]; then
          attempt_message="second"
          short_attempt_message="2nd"
        elif [[ "${restore_attempts}" == '1' ]]; then
          attempt_message="third"
          short_attempt_message="3rd"
        elif [[ "${restore_attempts}" == '2' ]]; then
          attempt_message="fourth"
          short_attempt_message="4th"
        elif [[ "${restore_attempts}" == '3' ]]; then
          attempt_message="fifth"
          short_attempt_message="5th"
        fi
        mongo_wait_initilize="0"
        until "${mongocommand}" --port 27117 --eval "print(\"waited for connection\")" &>> "${eus_dir}/logs/mongodb-initialize-waiting.log"; do
          ((mongo_wait_initilize=mongo_wait_initilize+1))
          echo -ne "\\r${YELLOW}#${RESET} Waiting for MongoDB to initialize before starting the ${attempt_message} attempt... ${mongo_wait_initilize}/5"
          sleep 60
          if [[ "${mongo_wait_initilize}" -gt '5' ]]; then abort_reason="MongoDB did not respond within the set time frame... Please reach out to Glenn R."; abort; fi
        done
        if [[ "${mongo_wait_initilize}" -gt '0' ]]; then echo -e ""; fi
        echo -e "${GRAY_R}#${RESET} Trying to import \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" into the UniFi Network Application database for the ${attempt_message} time..."
        echo -e "\\n------- Restoring MongoDB in the ${mongodb_upgrade_from_version_with_dots} to ${mongo_version_max_with_dot} Upgrade Process (${short_attempt_message} run) ------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-database-import.log"
        sleep 2
        # shellcheck disable=SC2086
        if mongorestore --port 27117 ${gzip_mongodb_option} ${numparallelcollections_mongodb_option} --drop "${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}" &>> "${eus_dir}/logs/unifi-database-import.log"; then
          echo -e "${GREEN}#${RESET} Successfully imported \"${unifi_db_eus_dir}/unifi_db/unifi-database-${mongodb_upgrade_date}\" into the UniFi Network Application database in the ${attempt_message} run! \\n"
          shutdown_mongodb
          break
        else
          echo -e "${RED}#${RESET} Failed to import data to the UniFi Network Application database in the ${attempt_message} run... \\n"
        fi
        if [[ "${restore_attempts}" -ge '3' ]]; then shutdown_mongodb; unifi_database_move_sucess="true"; mongodb_upgrade_import_failure="true"; abort_reason="Failed to import the data into the UniFi Network Application database, variable restore_attempts is great than 3 (${restore_attempts})"; abort_function_skip_reason="true"; abort; fi
        ((restore_attempts=restore_attempts+1))
      done
    fi
  fi
  chown -R "${unifi_database_location_user}":"${unifi_database_location_group}" "${unifi_database_location}" &> /dev/null
  if ! [[ -d "/var/run/unifi" ]]; then /usr/sbin/unifi-network-service-helper create-dirs &>> "${eus_dir}/logs/unifi-var-run-missing.log"; fi
  #
  mongodb_org_v="$("$(which dpkg)" -l | grep -E "(mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/\.//g' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  mongodb_org_v_with_dot="$("$(which dpkg)" -l | grep -E "(mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | grep -i "^ii\\|^hi\\|^ri\\|^pi\\|^ui" | awk '{print $3}' | sed 's/.*://' | sed 's/-.*//g' | sed 's/+.*//g' | sort -V | tail -n 1)"
  if [[ "${mongo_version_max}" =~ (44|70|80) ]] || [[ "${mongodb_org_v::2}" =~ (44|70|80) ]]; then mongodb_upgrade_system_propties; fi
  while read -r unifi_package; do
    echo -e "${GRAY_R}#${RESET} Starting service ${unifi_package}..."
    if systemctl start "${unifi_package}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log"; then
      echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"
    else
      if [[ "${unifi_package}" == "unifi" ]]; then old_systemd_version_check; check_service_timeoutsec_increase; fi
      if [[ "${old_systemd_version}" == 'true' && "${unifi_package}" == "unifi" ]]; then
        if [[ "${old_systemd_version_check_unifi_restart}" == 'true'  ]]; then
          echo -e "${GREEN}#${RESET} Successfully started service ${unifi_package}! \\n"
        else
          abort_reason="Failed to start service ${unifi_package}."; abort
        fi
      else
        abort_reason="Failed to start service ${unifi_package}."; abort
      fi
    fi
  done < /tmp/EUS/mongodb/unifi_package_list
  if [[ "${mongodb_org_v::2}" =~ (36|44|70|80) ]]; then
    FeatureCompatibilityVersion="${mongodb_org_v_with_dot::3}"
    echo -e "${GRAY_R}#${RESET} Setting featureCompatibilityVersion to the new version..."
    check_count=0
    while [[ "${check_count}" -lt '60' ]]; do
      if [[ "${check_count}" == '3' ]]; then
        header
        echo -e "${GRAY_R}#${RESET} Checking if the MongoDB is responding to continue with setting featureCompatibilityVersion to ${FeatureCompatibilityVersion}... (this can take up to 60 seconds)"
        mongo_setfeaturecompatibilityversion_message="true"
      fi
      if [[ "${mongodb_org_v::2}" =~ (36|44|70|80) ]]; then
        if grep -sioq "confirm: true" /tmp/EUS/mongodb/setFeatureCompatibilityVersion.log; then
          "${mongocommand}" --quiet --port 27117 --eval 'db.adminCommand( { setFeatureCompatibilityVersion: "'"${FeatureCompatibilityVersion}"'", confirm: true } )' &> /tmp/EUS/mongodb/setFeatureCompatibilityVersion.log
        else
          "${mongocommand}" --quiet --port 27117 --eval 'db.adminCommand( { setFeatureCompatibilityVersion: "'"${FeatureCompatibilityVersion}"'" } )' &> /tmp/EUS/mongodb/setFeatureCompatibilityVersion.log
        fi
      fi
      if sed -e 's/ //g' -e 's/"//g' /tmp/EUS/mongodb/setFeatureCompatibilityVersion.log | grep -iq "ok:1"; then
        if [[ "${mongo_setfeaturecompatibilityversion_message}" == 'true' ]]; then
          echo -e "${YELLOW}#${RESET} MongoDB responded! The script will now continue with setting the featureCompatibilityVersion to ${FeatureCompatibilityVersion}! \\n"
          sleep 2
        fi
        echo -e "${GREEN}#${RESET} Successfully set featureCompatibilityVersion to ${FeatureCompatibilityVersion}! \\n"
        success_setfeaturecompatibilityversion="true"
        break
      else
        ((check_count=check_count+1))
        sleep 1
      fi
    done
    if [[ "${success_setfeaturecompatibilityversion}" != 'true' ]]; then
      echo -e "${RED}#${RESET} Failed to set featureCompatibilityVersion to ${FeatureCompatibilityVersion}! \\n${RED}#${RESET} We will keep featureCompatibilityVersion untouched! \\n"
    fi
  fi
  while read -r unifi_package; do
    echo -e "${GRAY_R}#${RESET} Restarting service ${unifi_package}..."
    if systemctl restart "${unifi_package}" &>> "${eus_dir}/logs/mongodb_upgrade_${mongodb_upgrade_from_version::2}_to_${mongo_version_max}_systemctl.log"; then echo -e "${GREEN}#${RESET} Successfully restarted service ${unifi_package}! \\n"; else abort_reason="Failed to restart service ${unifi_package}."; abort; fi
  done < /tmp/EUS/mongodb/unifi_package_list
  rm --force /tmp/EUS/mongodb/unifi_package_list &> /dev/null
  sleep 6
  if [[ "${mongodb_upgrade_without_export_import}" != 'true' ]]; then
    header
    echo -e "${GRAY_R}#${RESET} The script created a few files during the database migration, this consumes $(du -sch "${unifi_db_eus_dir}/unifi_db/" 2> /dev/null | grep total$ | awk '{print $1}') on your system..."
    echo -e "${YELLOW}#${RESET} Please note: If you proceed, then there is no going back!... \\n\\n"
    while true; do
      read -rp $'\033[39m#\033[0m Would you like to delete the files created during the database migration? (y/N) ' yes_no
      case "$yes_no" in
         [Nn]*|"")
            echo -e "\\n${GREEN}#${RESET} Alrighty, will keep the files on your system!"
            sleep 3
		    break;;
         [Yy]*)
            while true; do
              read -rp $'\033[39m#\033[0m Are you able to log into the UniFi Network Application? (y/N) ' yes_no
              case "$yes_no" in
                 [Yy]*)
                    echo -e "\\n${GRAY_R}#${RESET} Alrighty, cleaning up the files for you..."
                    if rm -r "${unifi_db_eus_dir}/unifi_db/" &>> "${eus_dir}/logs/unifi_database_migration_cleanup.log"; then echo -e "${GREEN}#${RESET} Successfully removed the old UniFi Network Application database files!\\n"; else echo -e "${RED}#${RESET} Failed to remove the old UniFi Network Application database files..."; fi
                    break;;
                 [Nn]*|"")
                    echo -e "${YELLOW}#${RESET} Keeping the files.. since you mentioned that you cannot log in into the UniFi Network Application... \\n\\n"
                    break;;
                 *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
              esac
            done
		    sleep 3
		    break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  fi
  mv "${unifi_logs_location}/eus-run-mongod-import.log" "${eus_dir}/logs/eus-run-mongod-import.log" &> /dev/null
  mv "${unifi_logs_location}/eus-run-mongod-export.log" "${eus_dir}/logs/eus-run-mongod-export.log" &> /dev/null
  header
  echo -e "${GREEN}#${RESET} Successfully finished the MongoDB update! \\n\\n"
  jq '.scripts["'"$script_name"'"].tasks += {"mongodb-upgrade ('"${mongodb_upgrade_date}"')": [.scripts["'"$script_name"'"].tasks["mongodb-upgrade ('"${mongodb_upgrade_date}"')"][0] + {"status":"success"}]}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  eus_database_move
  check_unifi_folder_permissions_state="after"
  check_unifi_folder_permissions
  unset mongodb_upgrade_started_success_value
  if [[ "${unifi_update_mongodb_upgrade_process}" == 'true' ]]; then sleep 3; unifi_update_mongodb_upgrade_process_success="true"; else author; eus_exit 0; fi
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                              UniFi Network Application Statistics                                                                               #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

unifi_site_stats() {
  local site health_json site_json
  local adopted_aps adopted_switches adopted_gateways adopted_total
  local max_name_len=30 name_col_width=4 rule i sum_of_sites=0
  local aps_col_width=3 switches_col_width=2 gateways_col_width=2 total_col_width=5
  local site_names=() site_aps=() site_switches=() site_gateways=() site_total=()
  local display_name
  site_stats_json_array=()
  for site in "${unifi_sites_list[@]}"; do
    health_json=$("${unifi_api_curl_cmd[@]}" "${unifi_api_baseurl}/api/s/${site}/stat/health")
    echo -e "$(date +%F-%T.%6N) | unifi_site_stats: fetched health for site '${site}' (desc='${site_desc_map[${site}]}')." &>> "${eus_dir}/logs/unifi-statistics.log"
    site_json=$(echo "${health_json}" | jq --arg site "${site}" --arg desc "${site_desc_map[${site}]}" '
      {
        ($site): {
          description: $desc,
          devices: (
            [.data[]? | select(.subsystem | test("^wlan|^lan|^wan"))
              | {
                  key: (if .subsystem == "wlan" then "access_points"
                        elif .subsystem == "lan" then "switches"
                        else "gateways" end),
                  value: {
                    users: (.num_user // 0),
                    guests: (.num_guest // 0),
                    iot: (.num_iot // 0),
                    adopted: (.num_adopted // 0),
                    disconnected: (.num_disconnected // 0),
                    disabled: (.num_disabled // 0),
                    pending: (.num_pending // 0)
                  }
                }]
            | from_entries
          )
        }
      }')
    adopted_aps=$(echo "${site_json}" | jq -r --arg site "${site}" '.[$site].devices.access_points.adopted // 0')
    adopted_switches=$(echo "${site_json}" | jq -r --arg site "${site}" '.[$site].devices.switches.adopted // 0')
    adopted_gateways=$(echo "${site_json}" | jq -r --arg site "${site}" '.[$site].devices.gateways.adopted // 0')
    adopted_total=$(( adopted_aps + adopted_switches + adopted_gateways ))
    site_json=$(echo "${site_json}" | jq --arg site "${site}" --argjson total "${adopted_total}" '.[$site] += {total_adopted: $total}')
    site_stats_json_array+=("${site_json}")
    # Truncate very long site names so the table stays readable; full name is still in the JSON.
    display_name="${site_desc_map[${site}]}"
    if [[ "${#display_name}" -gt "${max_name_len}" ]]; then
      display_name="${display_name:0:$(( max_name_len - 1 ))}…"
    fi
    site_names+=("${display_name}")
    site_aps+=("${adopted_aps}")
    site_switches+=("${adopted_switches}")
    site_gateways+=("${adopted_gateways}")
    site_total+=("${adopted_total}")
    (( sum_of_sites += adopted_total ))
    if [[ "${#display_name}" -gt "${name_col_width}" ]]; then name_col_width="${#display_name}"; fi
    if [[ "${#adopted_aps}" -gt "${aps_col_width}" ]]; then aps_col_width="${#adopted_aps}"; fi
    if [[ "${#adopted_switches}" -gt "${switches_col_width}" ]]; then switches_col_width="${#adopted_switches}"; fi
    if [[ "${#adopted_gateways}" -gt "${gateways_col_width}" ]]; then gateways_col_width="${#adopted_gateways}"; fi
    if [[ "${#adopted_total}" -gt "${total_col_width}" ]]; then total_col_width="${#adopted_total}"; fi
    echo -e "$(date +%F-%T.%6N) | unifi_site_stats: site '${site}' total_adopted=${adopted_total} (access_points=${adopted_aps}, switches=${adopted_switches}, gateways=${adopted_gateways})." &>> "${eus_dir}/logs/unifi-statistics.log"
  done
  (( aps_col_width += 2 ))
  (( switches_col_width += 2 ))
  (( gateways_col_width += 2 ))
  (( total_col_width += 2 ))
  header
  echo -e "${GREEN}#${RESET} UniFi Network Application Statistics"
  echo -e "${GRAY_R}#${RESET} APs = Access Points, SW = Switches, GW = Gateways\\n"
  printf " %-${name_col_width}s  %${aps_col_width}s%${switches_col_width}s%${gateways_col_width}s%${total_col_width}s\n" "Site" "APs" "SW" "GW" "Total"
  rule="$(printf '%*s' "$(( name_col_width + aps_col_width + switches_col_width + gateways_col_width + total_col_width + 1 ))" '' | tr ' ' '-')"
  echo " ${rule}"
  for i in "${!site_names[@]}"; do
    printf " %-${name_col_width}s  %${aps_col_width}s%${switches_col_width}s%${gateways_col_width}s%${total_col_width}s\n" "${site_names[$i]}" "${site_aps[$i]}" "${site_switches[$i]}" "${site_gateways[$i]}" "${site_total[$i]}"
  done
  echo " ${rule}"
  printf " %-${name_col_width}s  %${aps_col_width}s%${switches_col_width}s%${gateways_col_width}s${GREEN}%${total_col_width}s${RESET}\n" "TOTAL" "" "" "" "${sum_of_sites}"
  echo ""
}

application_statistics() {
  if [[ "${executed_unifi_credentials}" != 'true' ]]; then
    unifi_credentials
    executed_unifi_credentials="true"
  fi
  echo -e "$(date +%F-%T.%6N) | application_statistics started." &>> "${eus_dir}/logs/unifi-statistics.log"
  unifi_login
  unifi_list_sites
  if [[ "${#unifi_sites_list[@]}" -eq 0 ]]; then
    echo -e "$(date +%F-%T.%6N) | application_statistics: no sites found via unifi_sites_list, aborting." &>> "${eus_dir}/logs/unifi-statistics.log"
    header_red
    echo -e "${RED}#${RESET} No sites were found, unable to generate statistics.\\n"
    author
    eus_exit 1
  fi
  total_adopted="$("${mongocommand}" --quiet --port 27117 ace --eval "${mongoprefix}db.device.stats() )" | jq -r '.count // 0')"
  if ! [[ "${total_adopted}" =~ ^[0-9]+$ ]]; then
    echo -e "$(date +%F-%T.%6N) | application_statistics: total_adopted value '${total_adopted}' was not a valid integer, defaulting to 0." &>> "${eus_dir}/logs/unifi-statistics.log"
    total_adopted=0
  fi
  echo -e "$(date +%F-%T.%6N) | application_statistics: total_adopted=${total_adopted} (from db.device.stats())." &>> "${eus_dir}/logs/unifi-statistics.log"
  unifi_site_stats
  local sites_json complete_stats_json
  sites_json=$(printf '%s\n' "${site_stats_json_array[@]}" | jq -s 'add // {}')
  complete_stats_json=$(jq -n \
    --arg generated_at "$(date -Iseconds)" \
    --arg unifi_version "${unifi}" \
    --argjson total_adopted "${total_adopted}" \
    --argjson sites "${sites_json}" \
    '{
      generated_at: $generated_at,
      unifi_version: $unifi_version,
      total_adopted_devices: $total_adopted,
      sites: $sites
    }')
  json_time="$(date "+%Y%m%d_%H%M")"
  eus_directory_location="${eus_dir}"
  eus_create_directories "stats"
  echo "${complete_stats_json}" | jq '.' > "${eus_dir}/stats/complete_stats_${json_time}.json"
  jq -n --argjson total "${total_adopted}" '{total_adopted_devices: $total}' > "${eus_dir}/stats/total_adopted_${json_time}.json"
  echo -e "$(date +%F-%T.%6N) | application_statistics: wrote complete_stats_${json_time}.json and total_adopted_${json_time}.json." &>> "${eus_dir}/logs/unifi-statistics.log"
  # Keep only the 10 most recent of each file type.
  # shellcheck disable=SC2012,SC2086
  ls -t ${eus_dir}/stats/complete_stats_*.json 2> /dev/null | awk 'NR>10' | xargs -r rm -f
  # shellcheck disable=SC2012,SC2086
  ls -t ${eus_dir}/stats/total_adopted_*.json 2> /dev/null | awk 'NR>10' | xargs -r rm -f
  echo -e "\\n\\n${GREEN}#########################################################################${RESET}\\n"
  echo -e "${GRAY_R}#${RESET} Total adopted devices on this UniFi Network Application: ${GREEN}${total_adopted}${RESET}\\n"
  echo -e "${GRAY_R}#${RESET} Statistics json file is saved on the locations below: \\n${GRAY_R}-${RESET} \"${eus_dir}/stats/complete_stats_${json_time}.json\" \\n${GRAY_R}-${RESET} \"${eus_dir}/stats/total_adopted_${json_time}.json\"\\n\\n"
  author
  eus_exit 0
}

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                  Ask to keep script or delete                                                                                   #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

support_file_requests_opt_in() {
  if [[ "$(jq -r '.database["support-file-upload"]' "${eus_dir}/db/db.json")" != 'true' ]]; then
    opt_in_requests="$(jq -r '.database["opt-in-requests"]' "${eus_dir}/db/db.json")"
    ((opt_in_requests=opt_in_requests+1))
    if [[ "${opt_in_requests}" -ge '3' ]]; then
      opt_in_rotations="$(jq -r '.database["opt-in-rotations"]' "${eus_dir}/db/db.json")"
      ((opt_in_rotations=opt_in_rotations+1))
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '."database" += {"opt-in-rotations": "'"${opt_in_rotations}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg opt_in_rotations "$opt_in_rotations" '.database = (.database + {"opt-in-rotations": $opt_in_rotations})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq --arg opt_in_requests "0" '."database" += {"opt-in-requests": "'"${opt_in_requests}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg opt_in_requests "$opt_in_requests" '.database = (.database + {"opt-in-requests": $opt_in_requests})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    else
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
        jq '."database" += {"opt-in-requests": "'"${opt_in_requests}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq --arg opt_in_requests "$opt_in_requests" '.database = (.database + {"opt-in-requests": $opt_in_requests})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
  fi
}

support_file_upload_opt_in() {
  if [[ "$(jq -r '.database["support-file-upload"]' "${eus_dir}/db/db.json")" != 'true' && "$(jq -r '.database["opt-in-requests"]' "${eus_dir}/db/db.json")" == '0' ]]; then
    if [[ "${installing_required_package}" != 'yes' ]]; then
      if [[ "${script_option_skip}" != 'true' ]]; then echo -e "${GREEN}---${RESET}\\n"; fi
    else
      if [[ "${script_option_skip}" != 'true' ]]; then header; fi
    fi
    if [[ "${script_option_skip}" != 'true' ]]; then echo -e "${GRAY_R}#${RESET} The script generates support files when failures are detected, these can help Glenn R. to"; echo -e "${GRAY_R}#${RESET} improve the script quality for the Community and resolve your issues in future versions of the script.\\n"; read -rp $'\033[39m#\033[0m Do you want to automatically upload the support files? (Y/n) ' yes_no; fi
    case "$yes_no" in
        [Nn]*) upload_support_files="false";;
        *) upload_support_files="true";;
    esac
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '."database" += {"support-file-upload": "'"${upload_support_files}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg upload_support_files "$upload_support_files" '.database = (.database + {"support-file-upload": $upload_support_files})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}
support_file_upload_opt_in
support_file_requests_opt_in

script_removal() {
  if [[ "$(jq -r '.database["keep-script-on-system"]' "${eus_dir}/db/db.json")" != 'true' ]]; then
    header
    read -rp $'\033[39m#\033[0m Do you want to keep the script on your system after completion? (Y/n) ' yes_no
    case "$yes_no" in
        [Nn]*) keep_script_on_system="false";;
        *) keep_script_on_system="true";;
    esac
    if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
      jq '."database" += {"keep-script-on-system": "'"${keep_script_on_system}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    else
      jq --arg keep_script_on_system "$keep_script_on_system" '.database = (.database + {"keep-script-on-system": $keep_script_on_system})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
    fi
    eus_database_move
  fi
}
script_removal

free_space_check() {
  if [[ "$(df -B1 / | awk 'NR==2{print $4}')" -le '5368709120' ]]; then
    header_red
    echo -e "${YELLOW}#${RESET} You only have $(df -B1 / | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') of disk space available on \"/\"... \\n"
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to proceed with running the script? (y/N) ' yes_no
      case "$yes_no" in
         [Nn]*|"")
            free_space_check_response="Cancel script"
            free_space_check_date="$(date +%s)"
            echo -e "${YELLOW}#${RESET} OK... Please free up disk space before running the script again..."
            cancel_script_without_clearing_error="true"
            cancel_script
            break;;
         [Yy]*)
            free_space_check_response="Proceed at own risk"
            free_space_check_date="$(date +%s)"
            echo -e "${YELLOW}#${RESET} OK... Proceeding with the script.. please note that failures may occur due to not enough disk space... \\n"; sleep 10
            break;;
         *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
    if [[ -n "$(command -v jq)" ]]; then
      if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" && -e "${eus_dir}/db/db.json" ]]; then
        jq '.scripts."'"${script_name}"'" += {"warnings": {"low-free-disk-space": {"response": "'"${free_space_check_response}"'", "detected-date": "'"${free_space_check_date}"'"}}}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      else
        jq '.scripts."'"${script_name}"'" = (.scripts."'"${script_name}"'" | . + {"warnings": {"low-free-disk-space": {"response": "'"${free_space_check_response}"'", "detected-date": "'"${free_space_check_date}"'"}}})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
      fi
      eus_database_move
    fi
  fi
}
free_space_check

free_boot_space_check() {
  free_boot_space="$(df -B1 /boot | awk 'NR==2{print $4}')"
  if "$(which dpkg)" --list | grep -Ei 'linux-image|linux-headers|linux-firmware' | awk '{print $1}' | grep -iq "^iF" && [[ "${free_boot_space}" -le '322122547' && "${script_option_skip}" != 'true' ]]; then
    apt-get -y autoremove &>> "${eus_dir}/logs/boot-apt-cleanup.log"
    apt-get -y autoclean &>> "${eus_dir}/logs/boot-apt-cleanup.log"
    if [[ "$(df -B1 /boot | awk 'NR==2{print $4}')" == "${free_boot_space}" ]]; then
      if [[ "${free_boot_space}" -le '53687091' ]]; then
        header_red
        echo -e "${GRAY_R}#${RESET} You only have $(df -B1 /boot | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') of disk space available on \"/boot\".. Please expand or clean up old kernel images!"
        while true; do
          read -rp $'\033[39m#\033[0m Do you want to proceed with running the script? (y/N) ' yes_no
          case "$yes_no" in
             [Nn]*|"")
                free_boot_space_check_response="Cancel script"
                free_boot_space_check_date="$(date +%s)"
                echo -e "${YELLOW}#${RESET} OK... Please free up disk space before running the script again..."
                cancel_script_without_clearing_error="true"
                cancel_script
                break;;
             [Yy]*)
                free_boot_space_check_response="Proceed at own risk"
                free_boot_space_check_date="$(date +%s)"
                echo -e "${YELLOW}#${RESET} OK... Proceeding with the script.. please note that failures may occur due to not enough disk space... \\n"; sleep 10; skip_linux_images_recovery="true"
                break;;
             *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
          esac
        done
        if [[ -n "$(command -v jq)" ]]; then
          if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" && -e "${eus_dir}/db/db.json" ]]; then
            jq '.scripts."'"${script_name}"'" += {"warnings": {"low-free-boot-partition-space": {"response": "'"${free_boot_space_check_response}"'", "detected-date": "'"${free_boot_space_check_date}"'"}}}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
          else
            jq '.scripts."'"${script_name}"'" = (.scripts."'"${script_name}"'" | . + {"warnings": {"low-free-boot-partition-space": {"response": "'"${free_boot_space_check_response}"'", "detected-date": "'"${free_boot_space_check_date}"'"}}})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
          fi
          eus_database_move
        fi
      fi
    fi
    if [[ "${skip_linux_images_recovery}" != 'true' ]]; then
      while read -r linux_package; do
        if [[ "${free_boot_space_check_header_message}" != 'true' ]]; then header; free_boot_space_check_header_message="true"; fi
        echo -e "${GRAY_R}#${RESET} Trying to install ${linux_package}..."
        if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${linux_package}" &>> "${eus_dir}/logs/linux-package-install.log"; then
          echo -e "${GREEN}#${RESET} Successfully installed ${linux_package}! \\n"
        else
          check_unmet_dependencies
          broken_packages_check
          attempt_recover_broken_packages
          add_apt_option_no_install_recommends="true"; get_apt_options
          if "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_downgrade_option[@]}" "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${linux_package}" &>> "${eus_dir}/logs/linux-package-install.log"; then
            echo -e "${GREEN}#${RESET} Successfully installed ${linux_package}! \\n"
          else
            echo -e "${RED}#${RESET} Failed to install ${linux_package}, most likely because the system only has $(df -B1 /boot | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') on space available on \"/boot\"... \\n"; abort_function_skip_reason="true"; abort_reason="Failed to install ${linux_package} during the boot partition low disk space check."
            abort
          fi
          get_apt_options
        fi
      done < <(dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' | awk '$1 == "iF" {print $2}' | grep -Ei 'linux-image|linux-headers|linux-firmware')
    fi
  fi
}
free_boot_space_check

free_var_log_space_check() {
  if [[ "$(df --output=source / | tail -1)" != "$(df --output=source /var/log | tail -1)" && "${script_option_skip}" != 'true' ]]; then
    if [[ "$(df -B1 /var/log | awk 'NR==2{print $4}')" -le '26214400' ]]; then
      header_red
      echo -e "${YELLOW}#${RESET} You only have $(df -B1 /var/log | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') of disk space available on \"/var/log\"..."
      echo -e "${GRAY_R}#${RESET} How would you like to proceed?"
      echo -e "\\n${GRAY_R}---${RESET}\\n"
      echo -e " [   ${WHITE_R}1 ${RESET}   ]  |  Let the script attempt to clean up log files."
      echo -e " [   ${WHITE_R}2 ${RESET}   ]  |  Proceed with a higher failure risk."
      echo -e " [   ${WHITE_R}3 ${RESET}   ]  |  I want to free up disk space before attempting again."
      echo -e "\\n"
      read -rp $'Your choice | \033[39m' choice
      case "$choice" in
         1) echo -e "${GRAY_R}#${RESET} Attempting to clean up log files..."
            if find "/var/log" -name "*.log" -exec truncate -s 1M {} \;;then echo -e "${GREEN}#${RESET} Successfully cleaned up some log files! \\n"; else echo -e "${RED}#${RESET} Failed to clean up log files... \\n"; fi
            sleep 3
            free_var_log_space_check;;
         2) echo -e "${YELLOW}#${RESET} OK... Proceeding with the script.. please note that failures may occur due to not enough disk space... \\n"; sleep 10;;
         3) echo -e "${YELLOW}#${RESET} OK... Please free up disk space before running the script again...";  cancel_script_without_clearing_error="true"; cancel_script;;
	     *) header_red; echo -e "${GRAY_R}#${RESET} Option ${choice} is not a valid..."; sleep 3; free_var_log_space_check;;
      esac
    fi
  fi
}
free_var_log_space_check

free_disk_space_check() {
  local path="${1}"
  local min_gb="${2}"
  # Get available space in GB (integer)
  local free_gb
  free_gb="$(df -BG --output=avail "${path}" | tail -n 1 | sed 's/[[:space:]]//g; s/G//')"
  if (( free_gb < min_gb )); then
    echo -e "$(date +%F-%T.%6N) | ${path} has only $(df -B1 "${path}" | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') free (needs at least ${min_gb}GB)" &>> "${eus_dir}/logs/free-disk-space-check.log"
    echo -e "${YELLOW}#${RESET} ${path} has only $(df -B1 "${path}" | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') free (needs at least ${min_gb} GB)"
    cancel_script_without_clearing_error="true"
    cancel_script
  else
    echo -e "$(date +%F-%T.%6N) | ${path} has $(df -B1 "${path}" | awk 'NR==2{print $4}' | awk '{ split( "B KB MB GB TB PB EB ZB YB" , v ); s=1; while( $1>1024 && s<9 ){ $1/=1024; s++ } printf "%.1f %s", $1, v[s] }') free (≥ ${min_gb} GB)" &>> "${eus_dir}/logs/free-disk-space-check.log"
    return 0
  fi
}

not_running_proceed() {
  local app="${1:-network}"
  local app_pretty
  case "${app}" in
    uosserver) app_pretty="UniFi OS Server";;
    *)         app_pretty="UniFi Network Application";;
  esac
  echo -e "${RED}#${RESET} The ${app_pretty} is still not running.. you may experience login issues..."
  while true; do
    read -rp $'\033[39m#\033[0m Do you want to proceed anyway? (Y/n) ' yes_no
    case "$yes_no" in
        [Yy]*|"") break;;
        [Nn]*) cancel_script; break;;
        *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
    esac
  done
}

get_inactive_epoch() {
  local svc="${1}"
  local ts
  ts="$(systemctl show "${svc}" --property=InactiveEnterTimestamp --value 2>/dev/null)"
  if [[ -z "${ts}" || "${ts}" == "0" ]]; then echo "0"; return; fi
  date -d "${ts}" +%s 2>/dev/null || echo "0"
}

get_unit_timestamp_epoch() {
  local svc="${1}" property="${2}" ts
  ts="$(systemctl show "${svc}" --property="${property}" --value 2>/dev/null)"
  if [[ -z "${ts}" || "${ts}" == "0" ]]; then echo "0"; return; fi
  date -d "${ts}" +%s 2>/dev/null || echo "0"
}

get_unit_last_run_seconds() {
  local svc="${1}" enter_epoch exit_epoch
  enter_epoch="$(get_unit_timestamp_epoch "${svc}" ActiveEnterTimestamp)"
  exit_epoch="$(get_unit_timestamp_epoch "${svc}" ActiveExitTimestamp)"
  if [[ "${exit_epoch}" -gt "${enter_epoch}" && "${enter_epoch}" -gt 0 ]]; then echo "$(( exit_epoch - enter_epoch ))"; else echo "0"; fi
}

choose_start_service() {
  local crash_seconds="10" uos_enabled="true" unifi_enabled="true" uos_state unifi_state uos_run unifi_run uos_exit unifi_exit
  if [[ "$(systemctl is-enabled uosserver.service 2>/dev/null)" =~ ^(disabled|masked)$ ]]; then uos_enabled="false"; fi
  if [[ "$(systemctl is-enabled unifi.service 2>/dev/null)" =~ ^(disabled|masked)$ ]]; then unifi_enabled="false"; fi
  uos_state="$(systemctl is-active uosserver.service 2>/dev/null)"
  unifi_state="$(systemctl is-active unifi.service 2>/dev/null)"
  uos_run="$(get_unit_last_run_seconds uosserver.service)"
  unifi_run="$(get_unit_last_run_seconds unifi.service)"
  uos_exit="$(get_unit_timestamp_epoch uosserver.service ActiveExitTimestamp)"
  unifi_exit="$(get_unit_timestamp_epoch unifi.service ActiveExitTimestamp)"
  local uos_result unifi_result
  uos_result="$(systemctl show uosserver.service --property=Result --value 2>/dev/null)"
  unifi_result="$(systemctl show unifi.service --property=Result --value 2>/dev/null)"
  echo -e "$(date +%F-%T.%6N) | uosserver: enabled=\"${uos_enabled}\", state=\"${uos_state}\", last_run=\"${uos_run}s\", active_exit_epoch=\"${uos_exit}\" | unifi: enabled=\"${unifi_enabled}\", state=\"${unifi_state}\", last_run=\"${unifi_run}s\", active_exit_epoch=\"${unifi_exit}\"" &>> "${eus_dir}/logs/try-start-application.log"
  if [[ "${uos_enabled}" != "${unifi_enabled}" ]]; then
    if [[ "${uos_enabled}" == 'true' ]]; then start_service="uosserver"; else start_service="unifi"; fi
    choose_start_service_reason="only ${start_service} is enabled"
  elif [[ "${uos_state}" == 'failed' && "${unifi_state}" != 'failed' ]]; then
    start_service="unifi"; choose_start_service_reason="uosserver is in failed state"
  elif [[ "${unifi_state}" == 'failed' && "${uos_state}" != 'failed' ]]; then
    start_service="uosserver"; choose_start_service_reason="unifi is in failed state"
  elif [[ "${uos_run}" -lt "${crash_seconds}" && "${unifi_run}" -ge "${crash_seconds}" && "${uos_result}" != 'success' ]]; then
    start_service="unifi"; choose_start_service_reason="uosserver last ran ${uos_run}s (<${crash_seconds}s, looks like a crash), unifi ran ${unifi_run}s"
  elif [[ "${unifi_run}" -lt "${crash_seconds}" && "${uos_run}" -ge "${crash_seconds}" && "${unifi_result}" != 'success' ]]; then
    start_service="uosserver"; choose_start_service_reason="unifi last ran ${unifi_run}s (<${crash_seconds}s, looks like a crash), uosserver ran ${uos_run}s"
  elif [[ "${unifi_exit}" -gt "${uos_exit}" ]]; then
    start_service="unifi"; choose_start_service_reason="unifi was active more recently"
  else
    start_service="uosserver"; choose_start_service_reason="uosserver was active more recently, or tied (uosserver is preferred)"
  fi
  echo -e "$(date +%F-%T.%6N) | start_service=\"${start_service}\" because ${choose_start_service_reason}" &>> "${eus_dir}/logs/try-start-application.log"
}

unifi_network_application_running() {
  if [[ "$(systemctl is-active unifi.service 2>/dev/null)" =~ ^(active|activating|reloading)$ ]]; then return 0; fi
  local pid host_ns
  host_ns="$(readlink /proc/self/ns/pid 2>/dev/null)"
  for pid in $(pgrep -f '/usr/lib/unifi/lib/ace\.jar' 2>/dev/null); do
    [[ "$(readlink "/proc/${pid}/ns/pid" 2>/dev/null)" == "${host_ns}" ]] && return 0
  done
  return 1
}

uosserver_running() {
  [[ "$(systemctl is-active uosserver.service 2>/dev/null)" =~ ^(active|activating|reloading)$ ]]
}

uosserver_container_state() {
  local uos_user="uosserver" uos_uid
  uos_uid="$(id -u "${uos_user}" 2>/dev/null)" || return 0
  runuser -u "${uos_user}" -- env XDG_RUNTIME_DIR="/run/user/${uos_uid}" podman inspect --format '{{.State.Status}}' uosserver 2>/dev/null
}

uosserver_healthy() {
  local container_state
  if ! uosserver_running; then return 1; fi
  container_state="$(uosserver_container_state)"
  if [[ -z "${container_state}" ]]; then return 0; fi
  [[ "${container_state}" == "running" ]]
}

wait_for_uosserver_container_running() {
  local timeout="${1:-120}" waited="0"
  while [[ "${waited}" -lt "${timeout}" ]]; do
    if [[ "$(uosserver_container_state)" == "running" ]]; then return 0; fi
    sleep 3; waited="$(( waited + 3 ))"
  done
  return 1
}

wait_for_uos_server_ports_free() {
  local timeout="${1:-60}" waited="0" port in_use ports=()
  # Ports from uos_server_set_variables (the legacy 8443 port is only used by versions below 5.0.7).
  uos_server_set_variables
  for port in "${uos_server_web_port}" "${uos_server_http_captive_portal_port}" "${uos_server_https_captive_portal_port}" "${uos_server_captive_portal_redirector_1_port}" "${uos_server_captive_portal_redirector_2_port}" "${uos_server_device_inform_port}" "${uos_server_remote_logger_port}" "${uos_server_stun_port}" "${uos_server_mobile_speedtest_port}" "${uos_server_discovery_1_port}" "${uos_server_discovery_2_port}" "${uos_server_rabbitmq_port}" "${uos_server_identity_hub_port}" "${uos_server_management_wrapper_port}" "${uos_server_device_support_file_port}"; do
    if [[ -n "${port}" ]]; then ports+=("${port}"); fi
  done
  while [[ "${waited}" -lt "${timeout}" ]]; do
    in_use="false"
    for port in "${ports[@]}"; do
      if [[ -n "$(ss -ltun "( sport = :${port} )" 2>/dev/null | awk 'NR>1')" ]]; then in_use="true"; break; fi
    done
    if [[ "${in_use}" == 'false' ]]; then return 0; fi
    sleep 2; waited="$(( waited + 2 ))"
  done
  return 1
}

uos_server_network_application_conflict() {
  uos_server_restore_unifi="false"
  local yes_no="" choice="" container_state=""
  if ! dpkg -s unifi &>/dev/null; then return 0; fi
  uos_server_block_unifi_service
  if uosserver_healthy; then
    echo -e "$(date +%F-%T.%6N) | UniFi OS Server is healthy, no UniFi Network Application conflict handling required." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
    if unifi_network_application_running; then
      echo -e "$(date +%F-%T.%6N) | unifi.service state: \"$(systemctl is-active unifi.service 2>/dev/null)\", sub state: \"$(systemctl show unifi.service --property=SubState --value 2>/dev/null)\", restarts: \"$(systemctl show unifi.service --property=NRestarts --value 2>/dev/null)\" while the UniFi OS Server is healthy, stopping and disabling unifi.service." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
      header_red
      echo -e "${YELLOW}#${RESET} The UniFi Network Application service is running or trying to start while the UniFi OS Server is running..."
      echo -e "${YELLOW}#${RESET} Both use overlapping ports and would block the UniFi OS Server from starting after the upgrade.\\n"
      if ! stop_unifi_network_application; then
        abort_reason="Failed to stop the UniFi Network Application, which is required to upgrade the UniFi OS Server"
        abort
      fi
      echo -e "${GRAY_R}#${RESET} Disabling the UniFi Network Application..."
      if systemctl disable unifi.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"; then
        echo -e "${GREEN}#${RESET} Successfully disabled the UniFi Network Application! \\n"
      else
        echo -e "${RED}#${RESET} Failed to disable the UniFi Network Application... \\n"
      fi
    fi
    return 0
  fi
  if ! unifi_network_application_running; then
    echo -e "$(date +%F-%T.%6N) | UniFi OS Server isn't healthy, but the UniFi Network Application isn't running." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
    return 0
  fi
  container_state="$(uosserver_container_state)"
  echo -e "$(date +%F-%T.%6N) | UniFi OS Server isn't healthy (unit: \"$(systemctl is-active uosserver.service 2>/dev/null)\", container: \"${container_state:-unknown}\") while the UniFi Network Application is running." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  header_red
  echo -e "${YELLOW}#${RESET} The UniFi OS Server isn't running properly (container state: ${container_state:-unknown}), while the UniFi Network Application is running..."
  echo -e "${YELLOW}#${RESET} Both use overlapping ports and can't run at the same time.\\n"
  if [[ "${script_option_skip}" == 'true' ]]; then
    choice="2"
    echo -e "${GRAY_R}#${RESET} Skip option used, the UniFi Network Application will be started again after the upgrade of the UniFi OS Server... \\n"
  else
    echo -e "${WHITE_R}#${RESET} Which one do you want to run?\\n"
    echo -e "${WHITE_R}1${RESET} | UniFi OS Server ( the UniFi Network Application will be stopped and disabled )"
    echo -e "${WHITE_R}2${RESET} | UniFi Network Application ( the UniFi OS Server will only be stopped after being upgraded )\\n"
    while true; do
      read -rp $'\033[39m#\033[0m Your choice | \033[39m' choice
      case "${choice}" in
        1|2) break;;
        *) echo -e "\\n${RED}#${RESET} Invalid input, please enter 1 or 2...\\n"; sleep 3;;
      esac
    done
  fi
  echo -e "$(date +%F-%T.%6N) | Choice: \"${choice}\" (1 = UniFi OS Server, 2 = UniFi Network Application, skip: \"${script_option_skip}\")." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  if ! stop_unifi_network_application; then
    abort_reason="Failed to stop the UniFi Network Application, which is required to upgrade the UniFi OS Server"
    abort
  fi
  if [[ "${choice}" == '1' ]]; then
    echo -e "${GRAY_R}#${RESET} Disabling the UniFi Network Application..."
    if systemctl disable unifi.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"; then
      echo -e "${GREEN}#${RESET} Successfully disabled the UniFi Network Application! \\n"
    else
      echo -e "${RED}#${RESET} Failed to disable the UniFi Network Application... \\n"
    fi
  else
    uos_server_restore_unifi="true"
  fi
  if [[ "${container_state}" != "running" ]]; then
    echo -e "${GRAY_R}#${RESET} Restarting the UniFi OS Server..."
    systemctl reset-failed uosserver.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
    if systemctl restart uosserver.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log" && wait_for_uosserver_container_running 120; then
      echo -e "${GREEN}#${RESET} Successfully restarted the UniFi OS Server! \\n"
    else
      echo -e "${YELLOW}#${RESET} The UniFi OS Server container didn't start, continuing with the upgrade anyway... \\n"
      echo -e "$(date +%F-%T.%6N) | Container state after restart: \"$(uosserver_container_state)\"." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
    fi
  fi
}

uos_server_block_unifi_service() {
  uos_server_unifi_blocked="false"
  if [[ "$(systemctl is-enabled unifi.service 2>/dev/null)" == 'masked'* ]]; then return 0; fi
  if systemctl mask --runtime unifi.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"; then
    uos_server_unifi_blocked="true"
    echo -e "$(date +%F-%T.%6N) | Runtime masked unifi.service for the duration of the UniFi OS Server upgrade." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  fi
}

uos_server_unblock_unifi_service() {
  if [[ "${uos_server_unifi_blocked}" != 'true' ]]; then return 0; fi
  uos_server_unifi_blocked="false"
  if systemctl unmask --runtime unifi.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"; then
    echo -e "$(date +%F-%T.%6N) | Removed the runtime mask of unifi.service." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  fi
}

uos_server_restore_network_application() {
  uos_server_unblock_unifi_service
  if [[ "${uos_server_restore_unifi}" != 'true' ]]; then return 0; fi
  uos_server_restore_unifi="false"
  echo -e "${GRAY_R}#${RESET} Stopping the UniFi OS Server and starting the UniFi Network Application again..."
  echo -e "$(date +%F-%T.%6N) | Restoring the UniFi Network Application." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  systemctl stop uosserver.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  if ! wait_for_uos_server_ports_free 60; then
    echo -e "$(date +%F-%T.%6N) | Ports were still in use after stopping the UniFi OS Server." &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"
  fi
  if systemctl start unifi.service &>> "${eus_dir}/logs/uos-server-unifi-conflict.log"; then
    echo -e "${GREEN}#${RESET} Successfully started the UniFi Network Application! \\n"
  else
    echo -e "${RED}#${RESET} Failed to start the UniFi Network Application... \\n"
  fi
}

stop_unifi_network_application() {
  local waited="0"
  echo -e "${GRAY_R}#${RESET} Stopping the UniFi Network Application..."
  echo -e "$(date +%F-%T.%6N) | Stopping unifi.service..." &>> "${eus_dir}/logs/try-start-application.log"
  systemctl stop unifi.service &>> "${eus_dir}/logs/try-start-application.log"
  while unifi_network_application_running && [[ "${waited}" -lt 90 ]]; do sleep 3; waited="$(( waited + 3 ))"; done
  if unifi_network_application_running; then
    echo -e "$(date +%F-%T.%6N) | The UniFi Network Application was still running after ${waited} seconds..." &>> "${eus_dir}/logs/try-start-application.log"
    echo -e "${RED}#${RESET} Failed to stop the UniFi Network Application... \\n"
    return 1
  fi
  echo -e "$(date +%F-%T.%6N) | The UniFi Network Application stopped after ${waited} seconds." &>> "${eus_dir}/logs/try-start-application.log"
  echo -e "${GREEN}#${RESET} Successfully stopped the UniFi Network Application! \\n"
  return 0
}

try_start_application() {
  local start_service="" yes_no="" waited="0" u=""
  echo -e "\\n------- $(date +%F-%T.%6N) -------" &>> "${eus_dir}/logs/try-start-application.log"
  for u in uosserver unifi; do
    if [[ "$(systemctl is-active "${u}".service 2>/dev/null)" =~ ^(activating|deactivating)$ ]]; then
      echo -e "${GRAY_R}#${RESET} ${u}.service is still starting or stopping, waiting for it to settle (max 150 seconds)..."
      echo -e "$(date +%F-%T.%6N) | Waiting for ${u}.service to settle (state: \"$(systemctl is-active "${u}".service 2>/dev/null)\")..." &>> "${eus_dir}/logs/try-start-application.log"
      while [[ "$(systemctl is-active "${u}".service 2>/dev/null)" =~ ^(activating|deactivating)$ && "${waited}" -lt 150 ]]; do sleep 3; waited="$(( waited + 3 ))"; done
      echo -e "$(date +%F-%T.%6N) | ${u}.service state after waiting ${waited} seconds: \"$(systemctl is-active "${u}".service 2>/dev/null)\"" &>> "${eus_dir}/logs/try-start-application.log"
      echo -e "${GRAY_R}#${RESET} ${u}.service is now \"$(systemctl is-active "${u}".service 2>/dev/null)\" (waited ${waited} seconds). \n"
    fi
  done
  if systemctl cat uosserver.service &>/dev/null && systemctl cat unifi.service &>/dev/null; then
    choose_start_service
  elif systemctl cat uosserver.service &>/dev/null; then
    start_service="uosserver"
  elif systemctl cat unifi.service &>/dev/null; then
    start_service="unifi"
  fi
  echo -e "$(date +%F-%T.%6N) | start_service=\"${start_service}\", unifi running: \"$(unifi_network_application_running && echo true || echo false)\", uosserver running: \"$(uosserver_running && echo true || echo false)\", script_option_skip=\"${script_option_skip}\"" &>> "${eus_dir}/logs/try-start-application.log"
  case "${start_service}" in
    uosserver)
      if unifi_network_application_running; then
        echo -e "${YELLOW}#${RESET} The UniFi Network Application appears to be running already..."
        echo -e "${YELLOW}#${RESET} The UniFi OS Server uses overlapping ports, which means that the"
        echo -e "${YELLOW}#${RESET} UniFi Network Application has to be stopped in order to start the UniFi OS Server\\n"
        while true; do
          if [[ "${script_option_skip}" != 'true' ]]; then
            read -rp $'\033[39m#\033[0m Do you want to stop the UniFi Network Application and start the UniFi OS Server? (y/N) ' yes_no
          else
            yes_no="y"
            echo -e "${GRAY_R}#${RESET} Skip option used, preferring the UniFi OS Server over the UniFi Network Application... \\n"
          fi
          case "${yes_no}" in
            [Yy]*)
              echo -e "$(date +%F-%T.%6N) | Stopping the UniFi Network Application in favor of the UniFi OS Server (answer: \"${yes_no}\")." &>> "${eus_dir}/logs/try-start-application.log"
              if ! stop_unifi_network_application; then
                echo -e "$(date +%F-%T.%6N) | Not starting the UniFi OS Server, the UniFi Network Application couldn't be stopped." &>> "${eus_dir}/logs/try-start-application.log"
                echo -e "${RED}#${RESET} Not starting the UniFi OS Server, as both can't run at the same time... \\n"
                return
              fi
              break;;
            [Nn]*|"")
              echo -e "$(date +%F-%T.%6N) | Keeping the UniFi Network Application running, not starting the UniFi OS Server (answer: \"${yes_no}\")." &>> "${eus_dir}/logs/try-start-application.log"
              echo -e "${GRAY_R}#${RESET} Leaving the UniFi Network Application running, not starting the UniFi OS Server... \\n"
              return;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
          esac
        done
      fi
      echo -e "${GRAY_R}#${RESET} The UniFi OS Server does not appear to be running... Trying to start it..."
      systemctl reset-failed uosserver.service &>> "${eus_dir}/logs/try-start-application.log"
      if systemctl start uosserver.service &>> "${eus_dir}/logs/try-start-application.log"; then
        echo -e "${GREEN}#${RESET} Successfully started the UniFi OS Server! \\n"; sleep 3
      fi
      if ! systemctl is-active -q uosserver.service; then not_running_proceed uosserver; fi;;
    unifi)
      if uosserver_running; then
        echo -e "$(date +%F-%T.%6N) | The UniFi OS Server is running, not starting the UniFi Network Application." &>> "${eus_dir}/logs/try-start-application.log"
        echo -e "${YELLOW}#${RESET} The UniFi OS Server is running, not starting the UniFi Network Application as both can't run at the same time... \\n"
        return
      fi
      echo -e "${GRAY_R}#${RESET} The UniFi Network Application does not appear to be running... Trying to start it..."
      if systemctl start unifi &>> "${eus_dir}/logs/try-start-application.log"; then
        echo -e "${GREEN}#${RESET} Successfully started the UniFi Network Application! \\n"; sleep 3
      fi
      if ! systemctl is-active -q unifi; then not_running_proceed unifi; fi;;
  esac
}

not_running_dir_check() {
  if ! [[ -d "/var/run/unifi" ]]; then install -o unifi -g unifi -m 750 -d /var/run/unifi &>> "${eus_dir}/logs/unifi-var-run-missing.log"; fi
  if ! [[ -d "$(readlink -f /usr/lib/unifi/logs)" ]]; then install -o unifi -g unifi -m 750 -d "$(readlink -f /usr/lib/unifi/logs)" &>> "${eus_dir}/logs/unifi-logs-dir-missing.log"; fi
}

not_running_java_21_check() {
  # Failed to instantiate [ch.qos.logback.classic.LoggerContext] issue with temurin-21-jre 21.0.7.0.0+6-0
  # Could not find or load main class com.ubnt.ace.Launcher issue with openjdk-21-jre-headless 21.0.7
  if [[ "${architecture}" == "arm64" ]]; then
    cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | grep -i '^model name' | cut -f 2 -d ":" | awk '{$1=$1}1')"
    if [[ -z "${cpu_model_name}" ]]; then cpu_model_name="$(lscpu | tr '[:upper:]' '[:lower:]' | sed -n 's/^model name:[[:space:]]*//p')"; fi
    if [[ "${cpu_model_name}" =~ (cortex-a53) ]]; then
      java_install_check
    fi
  fi
}

version_ge() {
  [[ "$(printf '%s\n' "$1" "$2" | sort -V | head -n1)" == "$2" ]]
}

version_gt() {
  [[ "$1" != "$2" ]] && version_ge "$1" "$2"
}

uos_server_conf_check() {
  uos_server_conf_file_path="/var/lib/uosserver/server.conf"
  podman_version="$(dpkg-query -W -f='${Version}\n' podman 2> /dev/null | sed -E 's/^([0-9]+\.[0-9]+\.[0-9]+).*/\1/')"
  pasta_podman_version_required="4.9.3"
  # NETWORK_MODE check
  if version_gt "${uos_server_version}" "5.0"; then
    if version_ge "${podman_version}" "${pasta_podman_version_required}"; then
      uos_server_network_mode_supported="pasta"
    else
      uos_server_network_mode_supported="slirp4netns"
    fi
    if grep -q '^NETWORK_MODE=' "${uos_server_conf_file_path}" 2>/dev/null; then
      uos_server_network_mode_current="$(grep '^NETWORK_MODE=' "${uos_server_conf_file_path}" | head -n1 | sed 's/^NETWORK_MODE=//')"
      if [[ "${uos_server_network_mode_current}" != "${uos_server_network_mode_supported}" ]]; then
        echo -e "$(date +%F-%T.%6N) | Changing NETWORK_MODE from \"${uos_server_network_mode_current}\" to \"${uos_server_network_mode_supported}\"..." &>> "${eus_dir}/logs/uos-server-conf-check.log"
        if sed -i "s/^NETWORK_MODE=.*/NETWORK_MODE=${uos_server_network_mode_supported}/" "${uos_server_conf_file_path}"; then
          echo -e "$(date +%F-%T.%6N) | Successfully changed NETWORK_MODE from \"${uos_server_network_mode_current}\" to \"${uos_server_network_mode_supported}\"!" &>> "${eus_dir}/logs/uos-server-conf-check.log"
        else
          echo -e "$(date +%F-%T.%6N) | Failed to change NETWORK_MODE from \"${uos_server_network_mode_current}\" to \"${uos_server_network_mode_supported}\"..." &>> "${eus_dir}/logs/uos-server-conf-check.log"
        fi
      fi
    else
      echo -e "$(date +%F-%T.%6N) | NETWORK_MODE appears to be missing from ${uos_server_conf_file_path}, appending..." &>> "${eus_dir}/logs/uos-server-conf-check.log"
      if [[ -s "${uos_server_conf_file_path}" && -n "$(tail -c1 "${uos_server_conf_file_path}" 2>/dev/null)" ]]; then echo "" >> "${uos_server_conf_file_path}"; fi
      if echo "NETWORK_MODE=${uos_server_network_mode_supported}" >> "${uos_server_conf_file_path}"; then
        echo -e "$(date +%F-%T.%6N) | Successfully appended \"NETWORK_MODE=${uos_server_network_mode_supported}\" to ${uos_server_conf_file_path}!" &>> "${eus_dir}/logs/uos-server-conf-check.log"
      else
        echo -e "$(date +%F-%T.%6N) | Failed to append \"NETWORK_MODE=${uos_server_network_mode_supported}\" to ${uos_server_conf_file_path}..." &>> "${eus_dir}/logs/uos-server-conf-check.log"
      fi
    fi
  fi
}

if [[ "${limited_functionality}" == 'true' ]]; then
  if ! [[ "$(pgrep -f "/usr/lib/unifi" | grep -cv grep)" -ge "2" ]]; then
    if [[ "${installing_required_package}" != 'yes' ]]; then echo -e "\\n${GREEN}---${RESET}\\n"; else header; fi
    not_running_dir_check
    not_running_java_21_check
    echo -e "${GRAY_R}#${RESET} The UniFi Network Application does not appear to be running... Trying to start it..."
    if service unifi start &>/dev/null; then
      echo -e "${GREEN}#${RESET} Successfully started the UniFi Network Application! \\n"; sleep 3
    fi
    if ! [[ "$(pgrep -f "/usr/lib/unifi" | grep -cv grep)" -ge "2" ]]; then
      not_running_proceed
    fi
  fi
else
  unifi_or_uosserver_running="false"
  if systemctl is-active -q uosserver.service 2>/dev/null; then unifi_or_uosserver_running="true"; fi
  if systemctl is-active -q unifi 2>/dev/null; then unifi_or_uosserver_running="true"; fi
  if [[ "${unifi_or_uosserver_running}" == "false" ]]; then
    if [[ "${installing_required_package}" != 'yes' ]]; then echo -e "\\n${GREEN}---${RESET}\\n"; else header; fi
    not_running_dir_check
    not_running_java_21_check
    try_start_application
  fi
fi

mongodb_repair_required_check() {
  last_match_line="$(grep -n 'SERVER RESTARTED' /usr/lib/unifi/logs/mongod.log 2> /dev/null | tail -n 1 | cut -d: -f1)"
  if [[ -n "${last_match_line}" ]]; then
    if tail -n +$((last_match_line + 1)) /usr/lib/unifi/logs/mongod.log | grep -iaEq "WT_NOTFOUND: item not found, terminating|__wt_panic|An incomplete repair has been detected!"; then
      database_repair_required="true"
    fi
  fi
  if [[ "${database_repair_required}" == 'true' ]]; then
    unifi_database_location="$(readlink -f /usr/lib/unifi/data/db)"
    unifi_database_location_user="$(stat -c "%U" "${unifi_database_location}")"
    unifi_database_location_group="$(stat -c "%G" "${unifi_database_location}")"
    repair_unifi_database
  fi
}
mongodb_repair_required_check

while read -r mongodb_upgrade_log_file; do
  mongodb_upgrade_log_file_epoch_time="$( (stat "${mongodb_upgrade_log_file}" | awk '/Birth:/{print $2, $3}' || find "$(dirname "${mongodb_upgrade_log_file}")" -maxdepth 1 -name "$(basename "${mongodb_upgrade_log_file}")" -printf '%TY-%Tm-%Td %TH:%TM:%TS\n') | xargs -I{} date --date="{}" +"%s" )"
  if [[ "${mongodb_upgrade_log_file_epoch_time}" -lt "1705096140" ]]; then # Check if file is before 12 Jan 2024.
    echo -e "$(date +%F-%T.%6N) | Log file \"${mongodb_upgrade_log_file}\" epoch time is ${mongodb_upgrade_log_file_epoch_time}, changing variable check_multiple_default_lan_networks to true..." &>> "${eus_dir}/logs/cleanup-multiple-default-lan-networks.log"
    check_multiple_default_lan_networks="true"
  fi
done < <(find "${eus_dir}/logs/" -type f -name "mongodb_upgrade*")
if [[ "${check_multiple_default_lan_networks}" == 'true' ]]; then cleanup_multiple_default_lan_networks; if [[ "${exit_after_check_multiple_default_lan_networks}" == 'true' ]]; then cancel_script; else sleep 3; fi; fi

if [[ "$(jq '.database | has("mongodb-key-check-reset")' "${eus_dir}/db/db.json")" == 'true' ]]; then
  jq 'del(.database."mongodb-key-check-reset")' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  eus_database_move
fi

# Expired MongoDB key check
while read -r mongodb_repo_version; do
  # Update the MongoDB keys if there are multiple in 1 file.
  while read -r mongodb_repository_list; do
    if [[ "$(gpg "$(grep -iE "(signed-by=|Signed-By:|Signed-By )[[:space:]]*[^ ]*" "${mongodb_repository_list}" | sed -E 's/.*(signed-by=|Signed-By:|Signed-By )[[:space:]]*([^ ]*).*/\2/' | head -n 1)" 2>&1 | grep -c "^pub")" -gt "1" ]]; then
      if [[ "${mongodb_repo_version//./}" =~ (30|32|34|36|40|42|44|50|60|70|80) ]]; then
        mongodb_key_update="true"
        mongodb_version_major_minor="${mongodb_repo_version}"
        mongodb_org_v="${mongodb_repo_version//./}"
        add_mongodb_repo
        continue
      fi
    fi
  done < <(grep -sriIl "${mongodb_repo_version} main\\|${mongodb_repo_version} multiverse" /etc/apt/sources.list /etc/apt/sources.list.d/)
  #
  if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/mongodb-release?version=${mongodb_repo_version}" 2> /dev/null | jq -r '.updated' 2> /dev/null)" -ge "$(jq -r '.database["mongodb-key-last-check"]' "${eus_dir}/db/db.json")" ]]; then
    if [[ "${expired_header}" != 'true' ]]; then if header; then expired_header="true"; fi; fi
    if [[ "${expired_mongodb_check_message}" != 'true' ]]; then if echo -e "${GRAY_R}#${RESET} Checking for expired MongoDB repository keys... \\n"; then expired_mongodb_check_message="true"; fi; fi
    if [[ "${expired_mongodb_check_message}" == 'true' ]]; then echo -e "${YELLOW}#${RESET} The script detected that the repository key for MongoDB version ${mongodb_repo_version} has been updated by MongoDB... \\n"; fi
    if [[ "${mongodb_repo_version//./}" =~ (30|32|34|36|40|42|44|50|60|70|80) ]]; then
      mongodb_key_update="true"
      mongodb_version_major_minor="${mongodb_repo_version}"
      mongodb_org_v="${mongodb_repo_version//./}"
      add_mongodb_repo
      continue
    fi
  fi
  while read -r repo_file; do
    if ! grep -ioq "trusted=yes" "${repo_file}" && [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/mongodb-release?version=${mongodb_repo_version}" 2> /dev/null | jq -r '.expired' 2> /dev/null)" == 'true' ]]; then
      if [[ "${expired_header}" != 'true' ]]; then if header; then expired_header="true"; fi; fi
      if [[ "${expired_mongodb_check_message}" != 'true' ]]; then if echo -e "${GRAY_R}#${RESET} Checking for expired MongoDB repository keys... \\n"; then expired_mongodb_check_message="true"; fi; fi
      if [[ "${mongodb_repo_version//./}" =~ (30|32|34|36|40|42|44|50|60|70|80) ]]; then
        if [[ "${expired_mongodb_check_message}" == 'true' ]]; then echo -e "${YELLOW}#${RESET} The script will add a new repository entry for MongoDB version ${mongodb_repo_version}... \\n"; fi
        mongodb_key_update="true"
        mongodb_version_major_minor="${mongodb_repo_version}"
        mongodb_org_v="${mongodb_repo_version//./}"
        add_mongodb_repo
      else
        eus_create_directories "repository/archived"
        if [[ "${expired_mongodb_check_message}" == 'true' ]]; then echo -e "\\n${GRAY_R}#${RESET} The repository for version ${mongodb_repo_version} will be moved to \"${eus_dir}/repository/archived/$(basename -- "${repo_file}")\"..."; fi
        if mv "${repo_file}" "${eus_dir}/repository/archived/$(basename -- "${repo_file}")" &>> "${eus_dir}/logs/repository-archiving.log"; then echo -e "${GREEN}#${RESET} Successfully moved the repository list to \"${eus_dir}/repository/archived/$(basename -- "${repo_file}")\"! \\n"; else echo -e "${RED}#${RESET} Failed to move the repository list to \"${eus_dir}/repository/archived/$(basename -- "${repo_file}")\"... \\n"; fi
        mongodb_expired_archived="true"
      fi
    fi
  done < <(grep -sriIl "${mongodb_repo_version} main\\|${mongodb_repo_version} multiverse" /etc/apt/sources.list /etc/apt/sources.list.d/)
  if [[ "${expired_mongodb_check_message_3}" != 'true' ]]; then if [[ "${expired_mongodb_check_message}" == 'true' && "${mongodb_key_update}" != 'true' && "${mongodb_expired_archived}" != 'true' ]]; then echo -e "${GREEN}#${RESET} The script didn't detect any expired MongoDB repository keys! \\n"; expired_mongodb_check_message_3="true"; sleep 3; fi; fi
done < <(find /etc/apt/ -name "*.list" -type f -print0 | xargs -0 cat | grep mongodb | grep -io "[0-9].[0-9]" | awk '!NF || !seen[$0]++')
if [[ "${mongodb_key_update}" == 'true' ]]; then run_apt_get_update_with_sha1_fallback; unset mongodb_key_update; get_mongodb_org_v; sleep 3; fi

if [[ "$(jq -r '.database["mongodb-key-last-check"]' "${eus_dir}/db/db.json")" == 'null' ]]; then
  mongodb_key_check_time="$(date +%s)"
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq --arg mongodb_key_check_time "${mongodb_key_check_time}" '."database" += {"mongodb-key-last-check": "'"${mongodb_key_check_time}"'"}' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq --arg mongodb_key_check_time "$mongodb_key_check_time" '.database = (.database + {"mongodb-key-last-check": $mongodb_key_check_time})' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
fi

daemon_reexec() {
  if [[ "${limited_functionality}" != 'true' ]]; then
    if ! systemctl daemon-reexec &>> "${eus_dir}/logs/daemon-reexec.log"; then
      echo -e "${RED}#${RESET} Failed to re-execute the systemctl daemon... \\n"
      sleep 3
    fi
  fi
}
daemon_reexec

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                       What Should we run?                                                                                       #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

build_menu() {
  MENU_ITEMS=()
  declare -A seen=()
  add_menu_item() {
    local item="${1}"
    local key="${item%%|*}"
    if [[ -z "${seen[$key]}" ]]; then
      MENU_ITEMS+=("${item}")
      seen["${key}"]=1
    fi
  }
  echo -e "\n------- $(date +%F-%T.%6N) -------" &>> "${eus_dir}/logs/build-menu.log"
  echo -e "$(date +%F-%T.%6N) | unifi_core_system=\"${unifi_core_system}\"" &>> "${eus_dir}/logs/build-menu.log"
  if [[ "${unifi_core_system}" == "true" ]]; then
    echo -e "$(date +%F-%T.%6N) | UniFi OS console detected, building the console menu..." &>> "${eus_dir}/logs/build-menu.log"
    add_menu_item "Update the UniFi Network Application|perform_application_upgrade=true"
    add_menu_item "Update UniFi Devices|only_run_unifi_devices_upgrade"
    add_menu_item "Update the UniFi Network Application and UniFi Devices|perform_application_upgrade=true; run_unifi_devices_upgrade"
    add_menu_item "Archive/Delete UniFi Network Application events, alarms and alerts|alert_event_option"
    add_menu_item "Get UniFi Network Application Statistics|application_statistics"
    add_menu_item "Cancel Script|cancel_script"
  else
    local network_installed="false" network_enabled="false" uos_installed="false" uos_enabled="false" show_network="false" show_uos="false" unifi_enabled_state uos_enabled_state network_running uos_running
    if "$(which dpkg)" -l unifi 2>/dev/null | awk '{print $1}' | grep -iqE "^ii|^hi"; then
      network_installed="true"
      unifi_enabled_state="$(systemctl is-enabled unifi 2>/dev/null)"
      if ! [[ "${unifi_enabled_state}" =~ ^(disabled|masked)$ ]]; then network_enabled="true"; fi
      echo -e "$(date +%F-%T.%6N) | dpkg reports the unifi package as installed, systemctl is-enabled unifi returned \"${unifi_enabled_state}\" (is-active: \"$(systemctl is-active unifi 2>/dev/null)\"), network_enabled=\"${network_enabled}\"" &>> "${eus_dir}/logs/build-menu.log"
    else
      echo -e "$(date +%F-%T.%6N) | dpkg doesn't report the unifi package as installed (\"$("$(which dpkg)" -l unifi 2>&1 | awk '/unifi/ {print $1}' | head -n1)\")" &>> "${eus_dir}/logs/build-menu.log"
    fi
    if systemctl list-unit-files uosserver.service 2>/dev/null | grep -q 'enabled\|disabled'; then
      uos_installed="true"
      uos_enabled_state="$(systemctl is-enabled uosserver 2>/dev/null)"
      if ! [[ "${uos_enabled_state}" =~ ^(disabled|masked)$ ]]; then uos_enabled="true"; fi
      echo -e "$(date +%F-%T.%6N) | uosserver.service unit file found, systemctl is-enabled uosserver returned \"${uos_enabled_state}\" (is-active: \"$(systemctl is-active uosserver 2>/dev/null)\"), uos_enabled=\"${uos_enabled}\"" &>> "${eus_dir}/logs/build-menu.log"
    else
      echo -e "$(date +%F-%T.%6N) | uosserver.service unit file not found" &>> "${eus_dir}/logs/build-menu.log"
    fi
    show_network="${network_installed}"
    show_uos="${uos_installed}"
    if [[ "${network_installed}" == 'true' && "${network_enabled}" == 'false' && "${uos_enabled}" == 'true' ]]; then
      show_network="false"
      echo -e "$(date +%F-%T.%6N) | Network application installed but disabled while UniFi OS Server is enabled, hiding the Network application options..." &>> "${eus_dir}/logs/build-menu.log"
    elif [[ "${uos_installed}" == 'true' && "${uos_enabled}" == 'false' && "${network_enabled}" == 'true' ]]; then
      show_uos="false"
      echo -e "$(date +%F-%T.%6N) | UniFi OS Server installed but disabled while the Network application is enabled, hiding the UniFi OS Server options..." &>> "${eus_dir}/logs/build-menu.log"
    fi
    # Both enabled: they can't run at the same time, so when exactly one of them is running, only offer that one.
    if [[ "${show_network}" == 'true' && "${show_uos}" == 'true' ]]; then
      network_running="false"; uos_running="false"
      if unifi_network_application_running; then network_running="true"; fi
      if uosserver_running; then uos_running="true"; fi
      echo -e "$(date +%F-%T.%6N) | Both sides are enabled, network_running=\"${network_running}\", uos_running=\"${uos_running}\"" &>> "${eus_dir}/logs/build-menu.log"
      if [[ "${network_running}" == 'true' && "${uos_running}" == 'false' ]]; then
        show_uos="false"
        echo -e "$(date +%F-%T.%6N) | Only the UniFi Network Application is running, hiding the UniFi OS Server options..." &>> "${eus_dir}/logs/build-menu.log"
      elif [[ "${uos_running}" == 'true' && "${network_running}" == 'false' ]]; then
        show_network="false"
        echo -e "$(date +%F-%T.%6N) | Only the UniFi OS Server is running, hiding the Network application options..." &>> "${eus_dir}/logs/build-menu.log"
      fi
    fi
    echo -e "$(date +%F-%T.%6N) | network_installed=\"${network_installed}\", network_enabled=\"${network_enabled}\", uos_installed=\"${uos_installed}\", uos_enabled=\"${uos_enabled}\" -> show_network=\"${show_network}\", show_uos=\"${show_uos}\"" &>> "${eus_dir}/logs/build-menu.log"
    if [[ "${show_network}" == 'true' ]]; then
      network_server_host="true"
      add_menu_item "Update the UniFi Network Application|perform_application_upgrade=true"
      add_menu_item "Update UniFi Devices|only_run_unifi_devices_upgrade"
      add_menu_item "Update the Operating System|os_upgrade"
      add_menu_item "Update the UniFi Network Application and UniFi Devices|perform_application_upgrade=true; run_unifi_devices_upgrade"
      add_menu_item "Archive/Delete UniFi Network Application events, alarms and alerts|alert_event_option"
      add_menu_item "Get UniFi Network Application Statistics|application_statistics"
    fi
    if [[ "${show_uos}" == 'true' ]]; then
      network_server_host="false"
      add_menu_item "Update the UniFi OS Server|perform_uos_upgrade=true"
      add_menu_item "Update the Operating System|os_upgrade"
    fi
    if [[ "${show_network}" == 'true' ]] && supports_mongo_upgrade; then
      add_menu_item "MongoDB upgrade to ${mongo_version_max_with_dot}|mongodb_upgrade"
      echo -e "$(date +%F-%T.%6N) | MongoDB upgrade to ${mongo_version_max_with_dot} is supported, adding it to the menu..." &>> "${eus_dir}/logs/build-menu.log"
    else
      echo -e "$(date +%F-%T.%6N) | MongoDB upgrade not added to the menu (show_network=\"${show_network}\", mongodb_upgrade_supported=\"${mongodb_upgrade_supported}\", mongo_version_max=\"${mongo_version_max}\", mongodb_org_v=\"${mongodb_org_v}\")" &>> "${eus_dir}/logs/build-menu.log"
    fi
    add_menu_item "Cancel Script|cancel_script"
    echo -e "$(date +%F-%T.%6N) | network_server_host=\"${network_server_host}\"" &>> "${eus_dir}/logs/build-menu.log"
  fi
  echo -e "$(date +%F-%T.%6N) | Menu built with ${#MENU_ITEMS[@]} items: $(printf '%s; ' "${MENU_ITEMS[@]%%|*}")" &>> "${eus_dir}/logs/build-menu.log"
}

print_menu() {
  local options=("$@")
  local idx=1
  local total_width=5
  for opt in "${options[@]}"; do
    local display
    if [[ "$opt" == *"|"* ]]; then
      display="${opt%%|*}" # Split on | if present
    elif [[ "$opt" == *"-"* ]]; then
      display="${opt%%-*}" # Split on - if present
    else
      display="$opt" # No delimiter, just show whole string
    fi
    local num_len=${#idx}
    local left=$(( (total_width - num_len) / 2 ))
    local right=$(( total_width - num_len - left ))
    printf " [ %*s%s%*s ]  |  %s\n" "${left}" "" "${idx}" "${right}" "" "${display}"
    ((idx++))
  done
  echo ""
}

handle_selection() {
  local choice="$1"
  if (( choice >= 1 && choice <= ${#MENU_ITEMS[@]} )); then
    local item="${MENU_ITEMS[$((choice-1))]}"
    local action
    if [[ "$item" == *"|"* ]]; then
      action="${item#*|}"
    elif [[ "$item" == *"-"* ]]; then
      action="${item#*-}"
    else
      action=""
    fi
    if [[ -n "$action" ]]; then
      eval "$action"
    fi
  else
    invalid_choice
  fi
}


invalid_choice() {
  echo -e "\n${RED}#${RESET} Invalid input, please answer with a number...\n"
  sleep 3
  script_option_run_question
}

script_option_run_question() {
  if [[ "${script_option_skip}" == 'true' ]]; then
    if [[ "${script_option_unifi_version}" == 'true' ]]; then
      non_interactive_application_upgrade="true"
      return
    fi
    if [[ "${script_option_uos_version}" == 'true' ]]; then
      perform_uos_upgrade="true"
      non_interactive_uos_upgrade="true"
      return
    fi
  fi
  header
  echo -e "  What would you like to perform?\\n\\n"
  build_menu
  print_menu "${MENU_ITEMS[@]}"
  read -rp $'Your choice | \033[39m' unifi_easy_update
  handle_selection "$unifi_easy_update"
}

supports_mongo_upgrade() {
  [[ "${mongodb_upgrade_supported}" == 'true' ]] && case "${mongo_version_max}" in
    36) [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34) ]] ;;
    44) [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42) ]] ;;
    70) [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42|44|50|60) ]] ;;
    80) [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42|44|50|60|70) ]] ;;
    *) false ;;
  esac
}
script_option_run_question

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                         Ask For Backup                                                                                          #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

if [[ "${perform_application_upgrade}" == 'true' ]]; then
  header
  if [[ "${non_interactive_application_upgrade}" != 'true' ]]; then
    echo -e "${GRAY_R}#${RESET} Would you like to create a backup of your UniFi Network Application?"
    echo -e "${GRAY_R}#${RESET} I highly recommend creating a UniFi Network Application backup!${RESET}\\n\\n"
    while true; do
      read -rp $'\033[39m#\033[0m Do you want to proceed with creating a backup? (Y/n) ' yes_no
      case "$yes_no" in
          [Yy]*|"")
            header
            echo -e "${GRAY_R}#${RESET} Starting the UniFi Network Application backup! \\n\\n"
            sleep 3
            if [[ "${executed_unifi_credentials}" != 'true' ]]; then
              unifi_credentials
              executed_unifi_credentials="true"
            fi
            unifi_login
            if [[ "${unifi_backup_cancel}" != 'true' ]]; then
              debug_check
              unifi_list_sites
              unifi_backup
              unifi_backup_check
            fi
            break;;
          [Nn]*)
            header_red
            echo -e "${GRAY_R}#${RESET} You choose not to create a backup! \\n\\n"
            sleep 2
            break;;
          *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
      esac
    done
  else
    echo -e "${YELLOW}#${RESET} Skipping the backup option because script in running in non-interactive mode. \\n"
    sleep 3
  fi
  if [[ "${non_interactive_application_upgrade}" != 'true' ]]; then
    if [[ "${glennr_unifi_backup}" != 'success' ]]; then
      header_red
      echo -e "${GRAY_R}#${RESET} You didn't create a backup of your UniFi Network Application! \\n\\n"
      while true; do
        read -rp $'\033[39m#\033[0m Do you want to proceed with updating your UniFi Network Application? (Y/n) ' yes_no
        case "$yes_no" in
            [Yy]*|"") break;;
            [Nn]*)
              header_red
              echo -e "${RED}#${RESET} You didn't download a backup!"
              echo -e "${RED}#${RESET} Please download a backup and rerun the script..\\n"
              echo -e "${RED}#${RESET} Cancelling the script!"
              eus_exit 1
              break;;
            *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
        esac
      done
    fi
  fi
fi

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                             Checks                                                                                              #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

if [[ "${perform_application_upgrade}" == 'true' ]]; then
  prevent_unifi_upgrade
  alert_event_cleanup
  if [[ "${backup_location}" == "custom" ]]; then
    if echo "$auto_dir" | grep -q '/$'; then
      cleanup_backup_files_dir="${auto_dir}glennr-unifi-backups/"
    else
      cleanup_backup_files_dir="$auto_dir/glennr-unifi-backups/"
    fi
  elif [[ "${backup_location}" == "sd_card" ]]; then
    cleanup_backup_files_dir="/data/glennr-unifi-backups/glennr-unifi-backups/"
  elif [[ "${backup_location}" == "sd_card_unifi_os" ]]; then
    cleanup_backup_files_dir="/sdcard/glennr-unifi-backups/glennr-unifi-backups/"
  elif [[ "${backup_location}" == "unifi_dir" ]]; then
    cleanup_backup_files_dir="/usr/lib/unifi/data/backup/glennr-unifi-backups/"
  fi
  if [[ -n "${cleanup_backup_files_dir}" ]]; then cleanup_backup_files; fi
fi

###################################################################################################################################################################################################
#                                                                                                                                                                                                 #
#                                                                                              JAVA                                                                                               #
#                                                                                                                                                                                                 #
###################################################################################################################################################################################################

if [[ "${perform_application_upgrade}" == 'true' && "${unifi_core_runnable_system}" != 'true' ]]; then java_install_check; fi

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                               Custom UniFi Network Application Download                                                                #
#                                                                                                                                                                        #
##########################################################################################################################################################################

if [[ "${script_option_custom_url}" == 'true' && "${perform_application_upgrade}" == 'true' ]]; then if [[ "${custom_url_down_provided}" == 'true' ]]; then custom_url_download_check; else custom_url_question; fi; fi

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                           UniFi Network Application download and installation                                                          #
#                                                                                                                                                                        #
##########################################################################################################################################################################

application_upgrade_releases() {
  db_version_check
  system_properties_check
  unifi_autobackup_dir_check
  keystore_alias_check
  if [[ "${unifi_native_system}" == 'true' ]]; then unifi_package_name="unifi-native"; else unifi_package_name="unifi"; fi
  unifi_current="$("$(which dpkg)" -l "${unifi_package_name}" | tail -n1 |  awk '{print $3}' | cut -d'-' -f1)"
  application_version_release="$(echo "${application_version}" | cut -d'-' -f1)"
  if [[ -e "/usr/lib/unifi/data/db/version" ]]; then
    unifi_database_version="$(grep -E '^[0-9.]+$' "/usr/lib/unifi/data/db/version")"
    if [[ "${unifi_current}" != "${unifi_database_version}" ]]; then
      if [[ "$(echo "${unifi_database_version}" | awk -F. '{print $1$2}')" -ge "$(echo "${application_version_release}" | awk -F. '{print $1$2}')" ]] && [[ "$(echo "${unifi_database_version}" | awk -F. '{print $3}')" -gt "$(echo "${application_version_release}" | awk -F. '{print $3}')" ]]; then
	    echo -e "${YELLOW}#${RESET} Your UniFi Network Application database is already migrated to version ${unifi_database_version}, the script will upgrade to that version instead."
        application_version_release="${unifi_database_version}"
      fi
    fi
  fi
  application_version_release_digit_1="$(echo "${application_version_release}" | cut -d'.' -f1)"
  application_version_release_digit_2="$(echo "${application_version_release}" | cut -d'.' -f2)"
  application_version_release_digit_3="$(echo "${application_version_release}" | cut -d'.' -f3)"
  application_current_digit_1="$(echo "${unifi_current}" | cut -d'.' -f1)"
  application_current_digit_2="$(echo "${unifi_current}" | cut -d'.' -f2)"
  application_current_digit_3="$(echo "${unifi_current}" | cut -d'.' -f3)"
  if [[ "${application_version_release_digit_1}" -gt "${application_current_digit_1}" ]]; then application_upgrade="yes"; fi
  if [[ "${application_version_release_digit_1}" == "${application_current_digit_1}" && "${application_version_release_digit_2}" -gt "${application_current_digit_2}" ]]; then application_upgrade="yes"; fi
  if [[ "${application_version_release_digit_1}" == "${application_current_digit_1}" && "${application_version_release_digit_2}" == "${application_current_digit_2}" && "${application_version_release_digit_3}" -gt "${application_current_digit_3}" ]]; then application_upgrade="yes"; fi
  if [[ "${application_current_digit_1}.${application_current_digit_2}.${application_current_digit_3}" == "${application_version_release_digit_1}.${application_version_release_digit_2}.${application_version_release_digit_3}" ]]; then application_upgrade="match"; fi
  if [[ "${application_upgrade}" == 'match' ]]; then
    header
	echo -e "${GRAY_R}#${RESET} Your UniFi Network Application is already running \"${unifi_current}\"...\\n\\n"
    author
    eus_exit 0
  elif [[ "${application_upgrade}" != 'yes' ]]; then
    header_red
	echo -e "${GRAY_R}#${RESET} You were about to downgrade your UniFi Network Application from \"${unifi_current}\" to \"${application_version_release}\".. Cancelling this upgrade..\\n\\n"
    author
    eus_exit 0
  fi
  first_digit_unifi="${application_version_release_digit_1}"
  second_digit_unifi="${application_version_release_digit_2}"
  third_digit_unifi="${application_version_release_digit_3}"
  if [[ "${cloudkey_generation}" == "1" ]]; then
    if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '3' ]]; then
      header_red
      echo -e "${GRAY_R}#${RESET} UniFi Network Application ${application_version_release_digit_1}.${application_version_release_digit_2}.${application_version_release_digit_3} is not supported on your Gen1 UniFi Cloudkey (UC-CK)."
      echo -e "${GRAY_R}#${RESET} The latest supported version on your Cloudkey is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=7.2" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
      echo -e "${GRAY_R}#${RESET} Consider upgrading to a Gen2 Cloudkey:"
      echo -e "${GRAY_R}#${RESET} UniFi Cloud Key Gen2       | https://store.ui.com/products/unifi-cloud-key-gen2"
      echo -e "${GRAY_R}#${RESET} UniFi Cloud Key Gen2 Plus  | https://store.ui.com/products/unifi-cloudkey-gen2-plus\\n\\n"
      author
      eus_exit 0
    fi
  fi
  if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
    if [[ "$(getconf LONG_BIT)" == '32' ]]; then
      header_red
      mongodb_server_version="$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')"
      if [[ "${mongodb_server_version::2}" -le "25" ]]; then unifi_latest_supported_version="7.3"; else unifi_latest_supported_version="7.4"; fi
      echo -e "${GRAY_R}#${RESET} Your 32-bit system/OS is no longer supported by UniFi Network Application ${application_version_release}!"
      echo -e "${GRAY_R}#${RESET} The latest supported version on your system/OS is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older..."
      echo -e "${GRAY_R}#${RESET} Consider upgrading to a 64-bit system/OS!\\n\\n"
      author
      eus_exit 0
    fi
  fi
  if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" == '4' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
    if [[ "${first_digit_unifi}" -gt '7' ]] || [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" -ge '5' ]]; then
      minimum_required_mongodb_version_dot="3.6"
      minimum_required_mongodb_version="36"
      unifi_latest_supported_version_number="7.4"
    elif [[ "${first_digit_unifi}" == '7' && "${second_digit_unifi}" == '4' ]]; then
      minimum_required_mongodb_version_dot="2.6"
      minimum_required_mongodb_version="26"
      unifi_latest_supported_version_number="7.3"
    fi
    mongodb_server_version="$("$(which dpkg)" -l | grep "^ii\\|^hi\\|^ri\\|^pi\\|^ui\\|^iU" | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//' -e 's/\.//g')"
    if [[ "${mongodb_server_version::2}" -lt "${minimum_required_mongodb_version}" ]]; then
      if [[ "${unifi_core_system}" == 'true' ]]; then
        if [[ "${os_codename}" == 'stretch' ]]; then
          header_red
          echo -e "${GRAY_R}#${RESET} UniFi Network Application ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} requires a newer version of UniFi OS."
          echo -e "${GRAY_R}#${RESET} The latest version that you can run with UniFi OS version $(cut -d'.' -f3,4,5 /usr/lib/version | sed 's/v//g') is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
          unifi_core_upgrade_message="true"
        else
          unifi_core_mongodb_upgrade_bypass="true"
        fi
      else
        header_red
        echo -e "${GRAY_R}#${RESET} UniFi Network Application ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi} requires MongoDB ${minimum_required_mongodb_version_dot} or newer."
        echo -e "${GRAY_R}#${RESET} The latest version that you can run with MongoDB version $("$(which dpkg)" -l | grep -E "(mongodb-server|mongodb-org-server|mongod-armv8|mongod-amd64)[[:space:]]" | awk '{print $3}' | sed -e 's/.*://' -e 's/-.*//' -e 's/+.*//') is $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) and older.. \\n\\n"
        if [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34) && "${mongo_version_max}" == "36" && "${mongodb_upgrade_supported}" == 'true' ]] || [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42) && "${mongo_version_max}" == "44" && "${mongodb_upgrade_supported}" == 'true' ]] || [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42|44|50|60) && "${mongo_version_max}" == "70" && "${mongodb_upgrade_supported}" == 'true' ]] || [[ "${mongodb_org_v::2}" =~ (24|26|30|32|34|36|40|42|44|50|60|70) && "${mongo_version_max}" == "80" && "${mongodb_upgrade_supported}" == 'true' ]]; then
          while true; do
            read -rp $'\033[39m#\033[0m Would you like to run the option to upgrade to MongoDB '"${mongo_version_max_with_dot}"'? (Y/n) ' yes_no
            case "$yes_no" in
                 [Yy]*|"")
                    unifi_update_mongodb_upgrade_process="true"
                    echo -e "${GRAY_R}#${RESET} OK... Starting the MongoDB Upgrade process..."
                    sleep 5
                    mongodb_upgrade
                    break;;
                 [Nn]*)
                    echo -e "${YELLOW}#${RESET} OK... Please re-execute the script when you feel ready!"
                    break;;
                 *) echo -e "\\n${RED}#${RESET} Invalid input, please answer Yes or No (y/n)...\\n"; sleep 3;;
            esac
          done
        else
          echo -e "${GRAY_R}#${RESET} The script will first update the UniFi Network Application to version $(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null) before updating to version ${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}... \\n"
	      sleep 5
          original_application_version="${application_version}"
          application_version="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/latest-application-release?app=network&version=${unifi_latest_supported_version_number}" 2> /dev/null | jq -r '.latest_version' 2> /dev/null)"
          application_upgrade_releases
          get_mongo_version_max
          application_version="${original_application_version}"
          application_upgrade_releases
          return 0
        fi
      fi
      if [[ "$(getconf LONG_BIT)" == '32' ]]; then
        echo -e "${GRAY_R}#${RESET} You're using a 32-bit OS.. please switch over to a 64-bit OS.\\n\\n"
      fi
      if [[ "${unifi_update_mongodb_upgrade_process_success}" != 'true' && "${unifi_core_mongodb_upgrade_bypass}" != 'true' ]]; then
        author
        eus_exit 0
      fi
    fi
  fi
  #if [[ "${application_current_digit_1}" -lt "9" && "${application_version_release_digit_1}" -ge "9" ]]; then usg_unsupported_notice; fi
  if [[ -s "/tmp/EUS/repository/unifi-repo-file" && "${release_stage}" == "S" ]]; then
    while read -r unifi_repo_file; do
      unifi_repo_file_version_current="$(grep -io "unifi-[0-9].[0-9]" "${unifi_repo_file}")"
      unifi_repo_file_version_new="unifi-${application_version_release_digit_1}.${application_version_release_digit_2}"
      sed -i "s/${unifi_repo_file_version_current}/${unifi_repo_file_version_new}/g" "${unifi_repo_file}" &>> "${eus_dir}/logs/unifi_repo_file_update.log"
    done < /tmp/EUS/repository/unifi-repo-file
  fi
  if [[ "${unifi_core_runnable_system}" != 'true' ]]; then java_install_check; fi
  header
  check_service_timeoutsec_increase
  if [[ "${unifi_core_runnable_system}" != 'true' ]]; then
    check_service_overrides
    old_systemd_version_check
    echo -e "${GRAY_R}#${RESET} Updating your UniFi Network Application version from ${unifi_current} to ${application_version_release}! \\n"
    echo -e "${GRAY_R}#${RESET} Downloading UniFi Network Application version ${application_version_release}..."
    if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?status" 2> "${eus_dir}/logs/locate-download.log" | jq -r '.availability' 2> "${eus_dir}/logs/locate-download.log")" == "OK" ]]; then
      fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${application_version_release}${unifi_core_glennr_api}" | jq -r '.download_link' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fw_update_gr_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${application_version_release}&server=archive${unifi_core_glennr_api}" | jq -r '.download_link' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    else
      fw_update_dl_link="$(curl "${curl_argument[@]}" "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${application_version_release_digit_1}&filter=eq~~version_minor~~${application_version_release_digit_2}&filter=eq~~version_patch~~${application_version_release_digit_3}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    fi
    if [[ "${unifi_deb_file_name}" == "unifi_sysvinit_all" ]]; then
      if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?status" 2> "${eus_dir}/logs/locate-download.log" | jq -r '.availability' 2> "${eus_dir}/logs/locate-download.log")" == "OK" ]]; then
        unifi_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=network&version=${first_digit_unifi}.${second_digit_unifi}.${third_digit_unifi}${unifi_core_glennr_api}" | jq -r '."sha256sum"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      else
        unifi_sha256sum="$(curl "${curl_argument[@]}" "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~${application_version_release_digit_1}&filter=eq~~version_minor~~${application_version_release_digit_2}&filter=eq~~version_patch~~${application_version_release_digit_3}&filter=eq~~platform~~debian" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[].sha256_checksum" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
      fi
    fi
    unifi_download_urls=()
    if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/geo" 2> /dev/null | jq -r '."continent_code"' 2> /dev/null)" == "EU" ]]; then
      if [[ -n "${fw_update_gr_dl_link}" ]]; then unifi_download_urls+=("${fw_update_gr_dl_link}"); fi
      if [[ -n "${fw_update_dl_link}" ]]; then unifi_download_urls+=("${fw_update_dl_link}"); fi
    else
      if [[ -n "${fw_update_dl_link}" ]]; then unifi_download_urls+=("${fw_update_dl_link}"); fi
      if [[ -n "${fw_update_gr_dl_link}" ]]; then unifi_download_urls+=("${fw_update_gr_dl_link}"); fi
    fi
    if [[ -n "${application_version}" ]]; then unifi_download_urls+=("https://dl.ui.com/unifi/${application_version}/${unifi_deb_file_name}.deb"); fi
    if [[ -n "${application_version_release}" ]]; then unifi_download_urls+=("https://dl.ui.com/unifi/${application_version_release}/${unifi_deb_file_name}.deb"); fi
    for unifi_download_url in "${unifi_download_urls[@]}"; do
      eus_tmp_deb_name="${unifi_deb_file_name}_${application_version_release}"
      eus_tmp_deb_var="unifi_temp"
      eus_tmp_directory_check
      echo -e "$(date +%F-%T.%6N) | Downloading ${unifi_download_url} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi-download.log"
      if curl "${nos_curl_argument[@]}" --output "${unifi_temp}" "${unifi_download_url}" &>> "${eus_dir}/logs/unifi-download.log"; then
        if command -v sha256sum &> /dev/null && [[ -n "${unifi_sha256sum}" ]]; then
          if [[ "$(sha256sum "$unifi_temp" | awk '{print $1}')" != "${unifi_sha256sum}" ]]; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${unifi_download_url} did not have sha256sum \"${unifi_sha256sum}\"..." &>> "${eus_dir}/logs/unifi-download.log"; continue; fi
        else
          if command -v dpkg-deb &> /dev/null; then if ! dpkg-deb --info "${unifi_temp}" &> /dev/null; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${unifi_download_url} was not a debian file format..." &>> "${eus_dir}/logs/unifi-download.log"; continue; fi; fi
        fi
        echo -e "${GREEN}#${RESET} Successfully downloaded UniFi Network version ${application_version_release}! \\n"; unifi_downloaded="true"; break
      elif [[ "${unifi_download_url}" =~ ^https:// ]]; then
        echo -e "$(date +%F-%T.%6N) | Downloading ${unifi_download_url/https:/http} to ${unifi_temp}" &>> "${eus_dir}/logs/unifi-download.log"
        if curl "${nos_curl_argument[@]}" --output "${unifi_temp}" "${unifi_download_url/https:/http:}" &>> "${eus_dir}/logs/unifi-download.log"; then
          if command -v sha256sum &> /dev/null && [[ -n "${unifi_sha256sum}" ]]; then
            if [[ "$(sha256sum "$unifi_temp" | awk '{print $1}')" != "${unifi_sha256sum}" ]]; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${unifi_download_url} did not have sha256sum \"${unifi_sha256sum}\"..." &>> "${eus_dir}/logs/unifi-download.log"; continue; fi
          else
            if command -v dpkg-deb &> /dev/null; then if ! dpkg-deb --info "${unifi_temp}" &> /dev/null; then echo -e "$(date +%F-%T.%6N) | The file downloaded via ${unifi_download_url/https:/http:} was not a debian file format..." &>> "${eus_dir}/logs/unifi-download.log"; continue; fi; fi
          fi
          echo -e "${GREEN}#${RESET} Successfully downloaded UniFi Network version ${application_version_release} (using HTTP)! \\n"; unifi_downloaded="true"; break
        fi
      fi
    done
    if [[ "${unifi_downloaded}" != 'true' ]]; then abort_reason="Failed to download UniFi Network version ${application_version_release}."; abort; else unset unifi_downloaded; fi
  fi
  first_digit_unifi="${application_version_release_digit_1}"
  second_digit_unifi="${application_version_release_digit_2}"
  third_digit_unifi="${application_version_release_digit_3}"
  unifi_deb_package_modification
  ignore_unifi_package_dependencies
  if version_ge "8.0" "$unifi_current" && version_ge "$application_version_release" "8.1"; then
    echo -e "${GRAY_R}#${RESET} Upgrading your UniFi Network Application from \"${unifi_current}\" to \"${application_version_release}\" could take up to ${unifi_upgrade_estimate_duration}"
    echo -e "${GRAY_R}#${RESET} because it needs to migrate $("${mongocommand}" --quiet --port 27117 ace_stat --eval "${mongoprefix}db.dpi.stats() )" 2> /dev/null | jq '.count' 2> /dev/null) Traffic Identification records..."
  else
    echo -e "${GRAY_R}#${RESET} Upgrading your UniFi Network Application from \"${unifi_current}\" to \"${application_version_release}\"..."
    echo -e "${GRAY_R}#${RESET} This process could take up to ${unifi_upgrade_estimate_duration}..."
  fi
  if [[ "$(dpkg-query --showformat='${version}' --show jq 2> /dev/null | sed -e 's/.*://' -e 's/-.*//g' -e 's/[^0-9.]//g' -e 's/\.//g' | sort -V | tail -n1)" -ge "16" ]]; then
    jq '.scripts."'"${script_name}"'" |= if .["upgrade-path"] | index("'"${application_current_digit_1}.${application_current_digit_2}.${application_current_digit_3} > ${application_version_release_digit_1}.${application_version_release_digit_2}.${application_version_release_digit_3}"'") | not then .["upgrade-path"] += ["'"${application_current_digit_1}.${application_current_digit_2}.${application_current_digit_3} > ${application_version_release_digit_1}.${application_version_release_digit_2}.${application_version_release_digit_3}"'"] else . end' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  else
    jq --arg script_name "$script_name" --arg current_app "$application_current_digit_1.$application_current_digit_2.$application_current_digit_3" --arg new_app "$application_version_release_digit_1.$application_version_release_digit_2.$application_version_release_digit_3" '.scripts[$script_name] |= (if (.["upgrade-path"] | type == "array") then if (.["upgrade-path"] | map(select(. == ($current_app + " > " + $new_app))) | length == 0) then .["upgrade-path"] += [$current_app + " > " + $new_app] else . end else .["upgrade-path"] = [$current_app + " > " + $new_app] end )' "${eus_dir}/db/db.json" > "${eus_dir}/db/db.json.tmp" 2>> "${eus_dir}/logs/eus-database-management.log"
  fi
  eus_database_move
  echo -e "\\n------- $(date +%F-%T.%6N) -------\\n" &>> "${eus_dir}/logs/unifi-update.log"
  check_dpkg_lock
  if [[ "${unifi_core_system}" != 'true' ]]; then
    echo "unifi unifi/has_backup boolean true" 2> /dev/null | debconf-set-selections
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND='noninteractive' "$(which dpkg)" -i ${dpkg_ignore_depends_flag} "${unifi_temp}" &>> "${eus_dir}/logs/unifi-update.log" 2>&1 &
    update_progress_pid="$!"
    monitor_update_progress_pid "${update_progress_pid}"
    wait "${update_progress_pid}"
    update_progress_exit_code="$?"
  else
    if [[ "${unifi_core_runnable_system}" == 'true' ]]; then
      uos runnable install unifi --progress --version="${application_version_release}" &>> "${eus_dir}/logs/unifi-update.log" 2>&1 &
      update_progress_pid="$!"
      monitor_update_progress_pid "${update_progress_pid}"
      wait "${update_progress_pid}"
      update_progress_exit_code="$?"
    else
      "${EUS_APT_ENV[@]}" env DEBIAN_FRONTEND='noninteractive' apt-get -y "${apt_options[@]}" -o Dpkg::Options::='--force-confdef' -o Dpkg::Options::='--force-confold' install "${unifi_temp}" &>> "${eus_dir}/logs/unifi-update.log" 2>&1 &
      update_progress_pid="$!"
      monitor_update_progress_pid "${update_progress_pid}"
      wait "${update_progress_pid}"
      update_progress_exit_code="$?"
    fi
  fi
  if [[ "${update_progress_exit_code}" -eq "0" ]]; then
    echo -e "${GREEN}#${RESET} Successfully updated UniFi Network version from ${unifi_current} to ${application_version_release}! \\n"
  else
    abort_reason="Failed to update the UniFi Network version from ${unifi_current} to ${application_version_release}."
    abort
  fi
  rm --force "${unifi_temp}" &> /dev/null
  sleep 3
  java_cleanup_not_required_versions
}

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                                UniFi OS Server download and installation                                                               #
#                                                                                                                                                                        #
##########################################################################################################################################################################

show_spinner() {
  local pid="${1}"
  local spinstr="|/-\\"
  local i="0"
  while ps -p "${pid}" > /dev/null 2>&1; do
    i=$(( (i + 1) % 4 ))
    printf "\r# [%c]" "${spinstr:$i:1}"
    sleep "0.1"
  done
  printf "\r\033[K"
}

internet_check_candidates_default=(
  "http://connectivitycheck.gstatic.com/generate_204|204|"
  "http://www.msftconnecttest.com/connecttest.txt|200|Microsoft Connect Test"
  "http://detectportal.firefox.com/success.txt|200|success"
)
internet_check_candidates_extended=(
  "${internet_check_candidates_default[@]}"
  "https://fw-update.ubnt.com/|404|"
  "https://deb.debian.org/debian/dists/trixie/|200|"
)
internet_check_candidates=("${internet_check_candidates_default[@]}")

internet_check_emit() {
  local log="${4//$'\n'/$'\x1f'}"
  printf '%s\x1e%s\x1e%s\x1e%s\n' "${1}" "${2}" "${3}" "${log}"
}

internet_check_one() {
  local candidate="${1}" timeout_seconds="${2}" connect_timeout_seconds="${3}" idx="${4}" log=""
  local url expected_status expected_body response wget_out status body curl_exit wget_exit reason redirect_url
  local remote_ip t_dns t_conn t_total meta host err_out body_snippet resolved detail ts
  local -a no_proxy_curl_args=()
  if [[ -n "${curl_proxy_arg[*]}" ]]; then no_proxy_curl_args=("${curl_proxy_arg[@]}"); fi
  IFS='|' read -r url expected_status expected_body <<< "${candidate}"
  status=""; body=""; reason=""; redirect_url=""; remote_ip=""; t_dns=""; t_conn=""; t_total=""; curl_exit=""; wget_exit=""; err_out=""
  host="${url#*://}"; host="${host%%/*}"
  if command -v curl &> /dev/null; then
    response="$(curl "${no_proxy_curl_args[@]}" --silent --show-error --proto '=http,https' --max-time "${timeout_seconds}" --connect-timeout "${connect_timeout_seconds}" --write-out $'\n@@META@@%{http_code}|%{remote_ip}|%{time_namelookup}|%{time_connect}|%{time_total}|%{redirect_url}@@END@@' "${url}" 2>&1)"
    curl_exit="$?"
    if [[ "${response}" == *"@@META@@"*"@@END@@"* ]]; then
      meta="${response##*@@META@@}"; meta="${meta%%@@END@@*}"
      body="${response%%@@META@@*}"; body="${body%$'\n'}${response##*@@END@@}"
    else
      meta=""; body="${response}"
    fi
    IFS='|' read -r status remote_ip t_dns t_conn t_total redirect_url <<< "${meta}"
    if [[ "${curl_exit}" -ne 0 ]]; then err_out="$(tr '\n' ' ' <<< "${body}")"; body=""; fi
    case "${curl_exit}" in
      0) ;;
      5) reason="could not resolve proxy";;
      6) reason="could not resolve host (DNS)";;
      7) reason="connection refused or network unreachable";;
      28) if [[ "${t_conn}" =~ ^(0(\.0+)?)?$ ]]; then reason="connect timed out after ${connect_timeout_seconds}s"; else reason="timed out after ${timeout_seconds}s"; fi;;
      35|51|58|59|60|77) reason="TLS/certificate error (curl ${curl_exit})";;
      *) reason="curl error ${curl_exit}";;
    esac
  elif command -v wget &> /dev/null; then
    wget_out="$(timeout --foreground "${connect_timeout_seconds}" wget -nv -S --tries=1 --max-redirect=0 --output-document=- "${url}" 2>&1)"
    wget_exit="$?"
    status="$(awk '/^ +HTTP\//{s=$2} END{print s}' <<< "${wget_out}")"
    redirect_url="$(tr -d '\r' <<< "${wget_out}" | awk 'tolower($1)=="location:"{u=$2} END{print u}')"
    body="$(sed -E 's/[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} URL:.*$//' <<< "${wget_out}" | grep -vE '^[[:space:]]*(HTTP/|[A-Za-z_-]+:)' || true)"
    if [[ -z "${status}" ]]; then
      err_out="$(tail -n1 <<< "${wget_out}")"
      case "${wget_exit}:${err_out}" in
        124:*) reason="connect timed out after ${connect_timeout_seconds}s";;
        *"unable to resolve"*) reason="could not resolve host (DNS)";;
        *"refused"*|*"unreachable"*) reason="connection refused or network unreachable";;
        *"ertificate"*) reason="TLS/certificate error (wget ${wget_exit})";;
        *) reason="wget error ${wget_exit}";;
      esac
    fi
  else
    internet_check_emit "${idx}" ok "" "$(date +%F-%T.%6N) | Neither curl nor wget is available, skipping the internet connectivity check..."
    return 0
  fi
  if [[ -z "${reason}" && "${status}" != "${expected_status}" ]]; then
    reason="unexpected HTTP status ${status} (expected ${expected_status})"
    redirect_url="$(tr -d '\134' <<< "${redirect_url}" | tr -cd '[:print:]' | cut -c1-200)"
    if [[ -n "${redirect_url}" ]]; then reason+=", redirected to ${redirect_url}"; fi
  fi
  if [[ -z "${reason}" && -n "${expected_body}" ]]; then
    body="$(tr -d '\r' <<< "${body}" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    if [[ "${body}" != "${expected_body}" ]]; then reason="unexpected response content (possible captive portal or filter)"; fi
  fi
  if [[ -z "${reason}" ]]; then
    internet_check_emit "${idx}" ok "" "$(date +%F-%T.%6N) | Internet connectivity confirmed via ${url}${remote_ip:+ (${remote_ip}, ${t_total}s)}."
    return 0
  fi
  resolved=""
  if [[ "${reason}" != *"(DNS)"* ]]; then resolved="$(timeout --foreground 3 getent ahosts "${host}" 2>/dev/null | awk '{print $1}' | sort -u | tr '\n' ' ' | sed 's/[[:space:]]*$//')"; fi
  detail="http ${status:-none}"
  if [[ -n "${curl_exit}" ]]; then detail="curl exit ${curl_exit}, ${detail}, dns ${t_dns}s, connect ${t_conn}s, total ${t_total}s"; fi
  if [[ -n "${wget_exit}" ]]; then detail="wget exit ${wget_exit}, ${detail}"; fi
  detail+=", resolved: ${resolved:-nothing}"
  body_snippet="$(tr -d '\r\134' <<< "${body}" | tr '\n' ' ' | tr -cd '[:print:]' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | cut -c1-200)"
  ts="$(date +%F-%T.%6N)"
  log="$({
    echo -e "${ts} | ${url} failed: ${reason}"
    echo -e "${ts} |   ${detail}"
    if [[ -n "${err_out}" && "${reason}" == *" error "* ]]; then echo -e "${ts} |   error: ${err_out}"; fi
    if [[ -n "${body_snippet}" ]]; then echo -e "${ts} |   response: ${body_snippet}"; fi
  })"
  internet_check_emit "${idx}" fail "${url} - ${reason}" "${log}"
  return 1
}

ensure_internet_connection() {
  local timeout_seconds="${1:-10}" connect_timeout_seconds="${2:-4}"
  local i fd bg_pid status failure log result="fail" winner_log=""
  local -a candidates=("${internet_check_candidates[@]}") fail_logs=()
  if [[ "${#candidates[@]}" -eq 0 ]]; then candidates=("${internet_check_candidates_default[@]}"); fi
  internet_check_failures=()
  echo -e "$(date +%F-%T.%6N) | Starting internet connectivity check..." &>> "${eus_dir}/logs/internet-check.log"
  exec {fd}< <(
    set -m
    # shellcheck disable=SC2154
    trap 'for pgid in $(jobs -p); do kill -- "-${pgid}" &> /dev/null; done; exit 0' TERM
    for i in "${!candidates[@]}"; do
      internet_check_one "${candidates[i]}" "${timeout_seconds}" "${connect_timeout_seconds}" "${i}" &
    done
    wait
  )
  bg_pid="$!"
  while IFS=$'\x1e' read -r -u "${fd}" _ status failure log; do
    log="${log//$'\x1f'/$'\n'}"
    if [[ "${status}" == "ok" ]]; then winner_log="${log}"; result="ok"; break; fi
    fail_logs+=("${log}")
    internet_check_failures+=("${failure}")
  done
  exec {fd}<&-
  if [[ -n "${bg_pid}" ]]; then kill "${bg_pid}" &> /dev/null || true; fi
  for log in "${fail_logs[@]}"; do echo -e "${log}" >> "${eus_dir}/logs/internet-check.log"; done
  if [[ "${result}" == "ok" ]]; then
    echo -e "${winner_log}" >> "${eus_dir}/logs/internet-check.log"
    internet_check_failures=()
    return 0
  fi
  echo -e "$(date +%F-%T.%6N) | All internet connectivity checks failed." &>> "${eus_dir}/logs/internet-check.log"
  return 1
}

uos_server_trixie_internet_check() {
  # Only needed when moving from UniFi OS Server 4.x/5.x (Bullseye) to 6.x or newer (Trixie migration).
  local current_base="${uos_version%%-*}" target_base="${uos_server_version%%-*}" failure joined
  local -a hints=()
  if [[ -z "${current_base}" || -z "${target_base}" ]]; then return 0; fi
  if version_ge "${current_base}" "6.0.0" || ! version_ge "${target_base}" "6.0.0"; then return 0; fi
  if version_ge "${target_base}" "6.1.0"; then internet_check_candidates=("${internet_check_candidates_extended[@]}"); else internet_check_candidates=("${internet_check_candidates_default[@]}"); fi
  echo -e "$(date +%F-%T.%6N) | Upgrade from ${current_base} to ${target_base} requires the Trixie migration, checking internet connection..." &>> "${eus_dir}/logs/internet-check.log"
  if ! ensure_internet_connection 10; then
    joined="${internet_check_failures[*]}"
    if [[ "${joined}" == *"(DNS)"* ]]; then hints+=("Check this server's DNS settings."); fi
    if [[ "${joined}" == *"timed out"* || "${joined}" == *"refused"* ]]; then hints+=("Check that your firewall allows outbound HTTP (port 80)$([[ "${#internet_check_candidates[@]}" -gt 3 ]] && echo " and HTTPS (port 443)"), over IPv4 and/or IPv6."); fi
    if [[ "${joined}" == *"TLS/certificate"* ]]; then hints+=("Check this server's date and time, and that the ca-certificates package is up to date."); fi
    if [[ "${joined}" == *"unexpected"* ]]; then hints+=("A proxy, captive portal or filter may be intercepting traffic."); fi
    if [[ "${joined}" == *"proxy"* ]]; then hints+=("Check the configured HTTP proxy address."); fi
    if [[ "${#hints[@]}" -eq 0 ]]; then hints+=("Check that this server can reach one of the servers above."); fi
    header_red
    echo -e "${RED}#${RESET} An active internet connection is required to finalize the Trixie migration (UniFi OS Server ${current_base} -> ${target_base})."
    echo -e "${RED}#${RESET} These hosts could not be reached:"
    for failure in "${internet_check_failures[@]}"; do echo -e "${RED}#${RESET} - ${failure#*://}"; done
    echo -e "${RED}#${RESET}"
    for hint in "${hints[@]}"; do echo -e "${RED}#${RESET} ${hint}"; done
    echo -e "${RED}#${RESET} Only one host needs to be reachable, then run the script again.\\n\\n"
    author
    eus_exit 1
  fi
}

uos_server_upgrade_process() {
  tmp_dir_candidates=("/tmp" "/var/tmp")
  uos_server_install_flags=()
  uos_server_tmp_dir=""
  for directory in "${tmp_dir_candidates[@]}"; do
    if [[ -d "${directory}" ]]; then
      uos_server_tmp_dir="${directory}"
      break
    fi
  done
  uos_server_set_variables
  uos_server_trixie_internet_check
  uos_server_network_application_conflict
  uos_server_own_pids=()
  if systemctl is-active --quiet uosserver.service 2>/dev/null; then
    uos_server_service_user="$(systemctl show uosserver.service --property=User --value 2>/dev/null)"
    uos_server_main_pid="$(systemctl show uosserver.service --property=MainPID --value 2>/dev/null)"
    mapfile -t uos_server_own_pids < <(
      if [[ -n "${uos_server_service_user}" ]]; then
        ps -u "${uos_server_service_user}" -o pid=,comm= 2>/dev/null | awk '$2 ~ /^(slirp4netns|pasta)$/ {print $1}'
      fi
      if [[ -n "${uos_server_main_pid}" && "${uos_server_main_pid}" != "0" ]]; then
        ps --ppid "${uos_server_main_pid}" -o pid= 2>/dev/null | tr -d " "
      fi
    )
    echo -e "$(date +%F-%T.%6N) | uosserver.service is running; PIDs exempt from port conflict check: ${uos_server_own_pids[*]}" &>> "${eus_dir}/logs/uos-server-ports-check.log"
  fi
  uos_server_ports_check
  # On versions below 5.1.0, stop uosserver before the upgrade attempt.
  if ! version_ge "${uos_version}" "5.1.0"; then
    if systemctl is-active --quiet uosserver.service 2>/dev/null; then
      header
      echo -e "${GRAY_R}#${RESET} Stopping the UniFi OS Server service..."
      echo -e "$(date +%F-%T.%6N) | Stopping uosserver.service before upgrade (version ${uos_version} is below 5.0.0)..." &>> "${eus_dir}/logs/uos-server-update.log"
      if systemctl stop uosserver.service &>> "${eus_dir}/logs/uos-server-update.log"; then
        echo -e "${GREEN}#${RESET} Successfully stopped the UniFi OS Server service! \\n"
        echo -e "$(date +%F-%T.%6N) | Successfully stopped uosserver.service." &>> "${eus_dir}/logs/uos-server-update.log"
        # On versions below 4.3.4, the container is not torn down by stopping the service.
        if ! version_ge "${uos_version}" "4.3.4"; then
          echo -e "${GRAY_R}#${RESET} Stopping the UniFi OS Server container..."
          echo -e "$(date +%F-%T.%6N) | Stopping uosserver container (version ${uos_version} is below 4.3.4)..." &>> "${eus_dir}/logs/uos-server-update.log"
          if uosserver stop &>> "${eus_dir}/logs/uos-server-update.log"; then
            echo -e "${GREEN}#${RESET} Successfully stopped the UniFi OS Server container! \\n"
            echo -e "$(date +%F-%T.%6N) | Successfully stopped uosserver container." &>> "${eus_dir}/logs/uos-server-update.log"
          else
            echo -e "${GRAY_R}#${RESET} Failed to stop the UniFi OS Server container, continuing anyway... \\n"
            echo -e "$(date +%F-%T.%6N) | Failed to stop uosserver container, continuing." &>> "${eus_dir}/logs/uos-server-update.log"
          fi
        fi
      else
        echo -e "${GRAY_R}#${RESET} Failed to stop the UniFi OS Server service... \\n"
        echo -e "$(date +%F-%T.%6N) | Failed to stop uosserver.service." &>> "${eus_dir}/logs/uos-server-update.log"
        abort_reason="Failed to stop uosserver.service before the upgrade process."
        abort
      fi
    fi
  fi
  free_disk_space_check "${uos_server_tmp_dir}" "2"
  free_disk_space_check "/var/lib" "1"
  free_disk_space_check "/home" "7"
  if [[ "${architecture}" == "amd64" ]]; then fwupdate_uos_server_platform="linux-x64"; elif [[ "${architecture}" == "arm64" ]]; then fwupdate_uos_server_platform="linux-arm64"; fi
  if [[ "$(curl "${curl_argument[@]}" https://api.glennr.nl/api/application-release?status 2> /dev/null | jq -r '.[]' 2> /dev/null)" == "OK" ]]; then
    fw_update_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=uosserver&version=${uos_server_version}&architecture=${architecture}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    fw_update_gr_dl_link="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=uosserver&version=${uos_server_version}&server=archive&architecture=${architecture}" | jq -r '."download_link"' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/application-release?app=uosserver&version=${uos_server_version}&architecture=${architecture}" | jq -r '.sha256sum' | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
  fi
  if [[ -z "${fw_update_dl_link}" ]]; then
    fw_update_dl_link="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~$(awk -F'.' '{print $1}' <<< "${uos_server_version}")&filter=eq~~version_minor~~$(awk -F'.' '{print $2}' <<< "${uos_server_version}")&filter=eq~~version_patch~~$(awk -F'.' '{print $3}' <<< "${uos_server_version}")&filter=eq~~platform~~${fwupdate_uos_server_platform}" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0]._links.data.href" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
    fw_update_dl_link_sha256sum="$(curl "${curl_argument[@]}" --location --request GET "https://fw-update.ui.com/api/firmware-latest?filter=eq~~version_major~~$(awk -F'.' '{print $1}' <<< "${uos_server_version}")&filter=eq~~version_minor~~$(awk -F'.' '{print $2}' <<< "${uos_server_version}")&filter=eq~~version_patch~~$(awk -F'.' '{print $3}' <<< "${uos_server_version}")&filter=eq~~platform~~${fwupdate_uos_server_platform}" 2> "${eus_dir}/logs/locate-download.log" | jq -r "._embedded.firmware[0].sha256_checksum" 2> "${eus_dir}/logs/locate-download.log" | sed '/null/d' 2> "${eus_dir}/logs/locate-download.log")"
  fi
  fw_update_dl_links=()
  if [[ "$(curl "${curl_argument[@]}" "https://api.glennr.nl/api/geo" 2> /dev/null | jq -r '."continent_code"' 2> /dev/null)" == "EU" ]]; then
    if [[ -n "${fw_update_gr_dl_link}" ]]; then fw_update_dl_links+=("${fw_update_gr_dl_link}"); fi
    if [[ -n "${fw_update_dl_link}" ]]; then fw_update_dl_links+=("${fw_update_dl_link}"); fi
  else
    if [[ -n "${fw_update_dl_link}" ]]; then fw_update_dl_links+=("${fw_update_dl_link}"); fi
    if [[ -n "${fw_update_gr_dl_link}" ]]; then fw_update_dl_links+=("${fw_update_gr_dl_link}"); fi
  fi
  header
  for fw_update_dl_link in "${fw_update_dl_links[@]}"; do
    local retry_count="0"
    local max_retries="2"
    while (( retry_count < max_retries )); do
      ((retry_count++))
      eus_tmp_directory_check
      uos_server_file_temp_file="$(mktemp "uos-server-${uos_server_version}_XXXXX" --tmpdir="${eus_tmp_directory_location}")"
      echo -e "$(date +%F-%T.%6N) | Downloading ${fw_update_dl_link} to ${uos_server_file_temp_file}" &>> "${eus_dir}/logs/uos-server-download.log"
      if [[ "${uos_server_download_message_printed}" != 'true' ]]; then 
        echo -e "${GRAY_R}#${RESET} Downloading UniFi OS Server version ${uos_server_version}... "
        uos_server_download_message_printed="true"
      fi
      curl "${nos_curl_argument[@]}" --output "${uos_server_file_temp_file}" "${fw_update_dl_link}" &>> "${eus_dir}/logs/uos-server-download.log" &
      curl_pid="$!"
      show_spinner "${curl_pid}"
      wait "${curl_pid}"
      curl_exit_code="$?"
      if [[ "${curl_exit_code}" -eq "0" ]]; then
        if command -v sha256sum &> /dev/null; then
          if [[ "$(sha256sum "${uos_server_file_temp_file}" | awk '{print $1}')" != "${fw_update_dl_link_sha256sum}" ]]; then
            printf "\r%s#%s Checksum mismatch, retrying (%s/%s)...\n" "${YELLOW}" "${RESET}" "${retry_count}" "${max_retries}"
            continue
          fi
        fi
        printf "\r"
        echo -e "${GREEN}#${RESET} Successfully downloaded UniFi OS Server version ${uos_server_version}! \n"
        uos_server_downloaded="true"
        break 2
      else
        printf "\r%s#%s Download failed, trying next link...\n" "${RED}" "${RESET}"
        break
      fi
    done
    if (( retry_count == max_retries )); then
      printf "%s#%s Max retries reached, trying different download links...\n" "${RED}" "${RESET}"
    fi
  done
  if version_ge "${uos_server_version}" "5.0.4"; then
    uos_server_install_flags+=( "--force-install" )
  fi
  uos_server_conf_check
  if dpkg -s unifi >/dev/null 2>&1; then
    if systemctl is-active --quiet unifi.service; then
      echo -e "$(date +%F-%T.%6N) | Stopping the unifi.service process..." &>> "${eus_dir}/logs/uos-server-service-conflict.log"
      if systemctl stop unifi.service >/dev/null 2>&1; then
        echo -e "$(date +%F-%T.%6N) | Successfully stopped the unifi.service process!" &>> "${eus_dir}/logs/uos-server-service-conflict.log"
      else
        echo -e "$(date +%F-%T.%6N) | Failed to stop the unifi.service process..." &>> "${eus_dir}/logs/uos-server-service-conflict.log"
      fi
    fi
  fi
  if [[ "${uos_server_downloaded}" == 'true' ]]; then
    unset uos_server_downloaded
    echo -e "${GRAY_R}#${RESET} Upgrading UniFi OS Server version ${uos_version} to ${uos_server_version}..."
    check_dpkg_lock
    if ! chmod +x "${uos_server_file_temp_file}" &>> "${eus_dir}/logs/uos-server-update.log"; then
      abort_reason="Failed to change the permissions on ${uos_server_file_temp_file}."
      abort
    fi
    if "${uos_server_file_temp_file}" --non-interactive "${uos_server_install_flags[@]}" &>> "${eus_dir}/logs/uos-server-update.log"; then
      echo -e "${GREEN}#${RESET} Successfully updated UniFi OS Server version ${uos_version} to ${uos_server_version}! \\n"
      sleep 3
      uos_server_restore_network_application
    else
      abort_reason="Failed to upgrade UniFi OS Server ${uos_version} to ${uos_server_version}."
      abort
    fi
  else
    abort_reason="Failed to download UniFi OS Server version ${uos_server_version}."
    abort
  fi
}

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                                     non-interactive Upgrade Process                                                                    #
#                                                                                                                                                                        #
##########################################################################################################################################################################

if [[ "${non_interactive_application_upgrade}" == 'true' ]]; then
  upgrade_start network
  if [[ "${application_version}" == "latest" ]]; then application_version="${latest_net_release}"; fi
  application_upgrade_releases
  upgrade_finished network
fi

if [[ "${non_interactive_uos_upgrade}" == 'true' ]]; then
  get_uos_server_version
  upgrade_start uosserver
  if [[ "${uos_server_version}" == "latest" ]]; then uos_server_version="${latest_uos_server_release}"; fi
  uos_server_upgrade_process
  upgrade_finished uosserver
fi

##########################################################################################################################################################################
#                                                                                                                                                                        #
#                                                           UniFi Network Application/OS Server Upgrade Process                                                          #
#                                                                                                                                                                        #
##########################################################################################################################################################################

run_upgrade_menu_for() {
  local app_key="$1" # "network" or "uosserver"
  local app_pretty current api_name latest latest_rc
  local fallback_versions=()
  case "$app_key" in
    network)
      fallback_versions=(
        "5.6.40" "5.6.42" "6.5.55" "7.0.25" "7.1.68-124045abd4" "7.2.97-fa3c0ace6e"
        "7.3.83-4501ffd244" "7.4.162-3116043f9f" "7.5.187-f57f5bf7ab" "8.0.28-66495b8e3a"
        "8.1.127-810cd1e59a" "8.2.93-1c329ecd26" "8.3.32-896f48ed11" "8.4.62-i3q2j125cz"
        "8.5.6-1x29lm155t" "8.6.9-0f45j609pu" "9.0.114-k5dy363g65" "9.1.120-e1aep1zs38"
        "9.2.87-uf39xch68k" "9.3.45-9iw96x349g" "9.4.19-0f76duk082" "9.5.21-6nxxr6v29z"
        "10.0.162-07s9p09k3a" "10.1.89" "10.2.105-2yiwv9j6z9" "10.3.58-2kp7io9bd2"
        "10.4.57-sdmmd510h6" "10.5.67-y6o74ax798" "10.6.109-6lh5suk17e"
      )
      app_pretty="UniFi Network Application"
      current="${unifi}"
      api_name="network"
      latest="${latest_net_release}"
      latest_rc="${latest_net_release_candidate}"
      ;;
    uosserver)
      fallback_versions=("4.2.23" "4.3.6" "5.0.8" "5.1.42" "6.0.24")
      app_pretty="UniFi OS Server"
      get_uos_server_version
      current="${uos_version}"
      api_name="unifi-os-server"
      latest="${latest_uos_server_release}"
      latest_rc="${latest_uos_server_release_candidate}"
      ;;
    *)
      echo "Unknown app key: ${app_key}" >&2
      return 1
      ;;
  esac
  echo -e "$(date +%F-%T.%6N) | [${app_key}] Starting run_upgrade_menu_for | current=${current} | current_base=${current%%-*} | latest=${latest} | latest_base=${latest%%-*} | latest_rc=${latest_rc} | latest_rc_base=${latest_rc%%-*} | fallback_count=${#fallback_versions[@]} | fallback_versions=${fallback_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  release_wanted
  echo -e "$(date +%F-%T.%6N) | [${app_key}] release_wanted completed | release_stage=${release_stage} | release_stage_friendly=${release_stage_friendly}" >> "${eus_dir}/logs/upgrade-menu.log"
  local all_versions=("${fallback_versions[@]}")
  local api_results http_code body curl_exit jq_exit
  local versions_source="fallback"
  local raw_latest_present="no"
  local base_latest_present="no"
  local raw_current_present="no"
  local base_current_present="no"
  api_results="$(curl "${curl_argument[@]}" -w "\n%{http_code}" "https://api.glennr.nl/api/list-releases?application=${api_name}")"
  curl_exit=$?
  if [[ ${curl_exit} -ne 0 || -z "${api_results}" ]]; then
    echo -e "$(date +%F-%T.%6N) | [${app_key}] API request failed before parsing, using fallback | curl_exit=${curl_exit} | api_name=${api_name} | versions_source=${versions_source} | fallback_count=${#all_versions[@]} | fallback_versions=${all_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  else
    http_code="$(echo "${api_results}" | tail -n1)"
    body="$(echo "${api_results}" | head -n -1)"
    echo "${body}" | jq -e . >/dev/null 2>&1
    jq_exit=$?
    if [[ "${http_code}" == "200" && "${jq_exit}" == 0 ]]; then
      mapfile -t all_versions < <(echo "${body}" | jq -r '.[]')
      versions_source="api"
      echo -e "$(date +%F-%T.%6N) | [${app_key}] API list accepted | curl_exit=${curl_exit} | http_code=${http_code} | jq_exit=${jq_exit} | versions_source=${versions_source} | count=${#all_versions[@]} | versions=${all_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
    else
      echo -e "$(date +%F-%T.%6N) | [${app_key}] API request failed or invalid JSON, using fallback | curl_exit=${curl_exit} | http_code=${http_code} | jq_exit=${jq_exit} | api_name=${api_name} | versions_source=${versions_source} | body=${body} | fallback_count=${#all_versions[@]} | fallback_versions=${all_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
    fi
  fi
  if printf '%s\n' "${all_versions[@]}" | grep -qx "${latest}"; then raw_latest_present="yes"; fi
  if printf '%s\n' "${all_versions[@]}" | grep -qE "^${latest%%-*}(-.*)?$"; then base_latest_present="yes"; fi
  if printf '%s\n' "${all_versions[@]}" | grep -qx "${current}"; then raw_current_present="yes"; fi
  if printf '%s\n' "${all_versions[@]}" | grep -qE "^${current%%-*}(-.*)?$"; then base_current_present="yes"; fi
  echo -e "$(date +%F-%T.%6N) | [${app_key}] Version presence check | versions_source=${versions_source} | latest=${latest} | latest_base=${latest%%-*} | raw_latest_present=${raw_latest_present} | base_latest_present=${base_latest_present} | current=${current} | current_base=${current%%-*} | raw_current_present=${raw_current_present} | base_current_present=${base_current_present}" >> "${eus_dir}/logs/upgrade-menu.log"
  # Remove RC from Stable lists when RC differs from Stable
  if [[ "${release_stage}" == "S" && -n "${latest_rc}" && "${latest_rc%%-*}" != "${latest%%-*}" ]]; then
    local tmp_versions=()
    local rc_base="${latest_rc%%-*}"
    echo -e "$(date +%F-%T.%6N) | [${app_key}] Applying RC filter for Stable stage | versions_source=${versions_source} | rc_base=${rc_base} | before_count=${#all_versions[@]} | before_versions=${all_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
    for v in "${all_versions[@]}"; do
      [[ "${v%%-*}" == "${rc_base}" ]] && continue
      tmp_versions+=("$v")
    done
    all_versions=("${tmp_versions[@]}")
    echo -e "$(date +%F-%T.%6N) | [${app_key}] RC filter applied | versions_source=${versions_source} | after_count=${#all_versions[@]} | after_versions=${all_versions[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  else
    echo -e "$(date +%F-%T.%6N) | [${app_key}] RC filter skipped | versions_source=${versions_source} | release_stage=${release_stage} | latest=${latest} | latest_rc=${latest_rc}" >> "${eus_dir}/logs/upgrade-menu.log"
  fi
  local options=()
  local skipped_same=()
  local skipped_not_newer=()
  local latest_in_options="no"
  local latest_raw_in_options="no"
  for v in "${all_versions[@]}"; do
    local base="${v%%-*}"
    if [[ "${base}" == "${current%%-*}" ]]; then
      skipped_same+=("${v}")
      continue
    fi
    if [[ "$(printf '%s\n%s\n' "${current%%-*}" "${base}" | sort -V | head -n1)" != "${base}" ]]; then
      options+=("${v}")
      [[ "${base}" == "${latest%%-*}" ]] && latest_in_options="yes"
      [[ "${v}" == "${latest}" ]] && latest_raw_in_options="yes"
    else
      skipped_not_newer+=("${v}")
    fi
  done
  echo -e "$(date +%F-%T.%6N) | [${app_key}] Option build completed | versions_source=${versions_source} | current=${current} | current_base=${current%%-*} | latest=${latest} | latest_base=${latest%%-*} | latest_in_options=${latest_in_options} | latest_raw_in_options=${latest_raw_in_options} | option_count=${#options[@]} | options=${options[*]} | skipped_same=${skipped_same[*]} | skipped_not_newer=${skipped_not_newer[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  if [[ "${release_stage}" == "RC" && -n "${latest_rc}" ]] && ! printf '%s\n' "${options[@]}" | grep -qE "^${latest_rc%%-*}(-.*)?$"; then
    options=("${latest_rc}" "${options[@]}")
    echo -e "$(date +%F-%T.%6N) | [${app_key}] RC mode prepend applied | versions_source=${versions_source} | latest_rc=${latest_rc} | options=${options[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  else
    echo -e "$(date +%F-%T.%6N) | [${app_key}] RC mode prepend skipped | versions_source=${versions_source} | release_stage=${release_stage} | latest_rc=${latest_rc}" >> "${eus_dir}/logs/upgrade-menu.log"
  fi
  options+=("Cancel")
  local display_options=()
  local opt display
  for opt in "${options[@]}"; do
    display="${opt}"
    [[ "${display}" == *"|"* ]] && display="${display##*| }"
    [[ "${display}" == *"-"* ]] && display="${display%%-*}"
    display_options+=("${display}")
  done
  local latest_display="${latest%%-*}"
  local latest_in_display_options="no"
  if printf '%s\n' "${display_options[@]}" | grep -qx "${latest_display}"; then
    latest_in_display_options="yes"
  fi
  echo -e "$(date +%F-%T.%6N) | [${app_key}] Final menu options | versions_source=${versions_source} | count=${#options[@]} | selectable_count=$((${#options[@]} - 1)) | latest_display=${latest_display} | latest_in_display_options=${latest_in_display_options} | options=${options[*]} | display_options=${display_options[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
  if [[ "${release_stage}" == 'S' && "${current%%-*}" == "${latest%%-*}" ]]; then
    echo -e "$(date +%F-%T.%6N) | [${app_key}] Auto-upgrade path triggered for Stable | versions_source=${versions_source} | current_base=${current%%-*} | latest_base=${latest%%-*}" >> "${eus_dir}/logs/upgrade-menu.log"
    if [[ "${app_key}" == "network" ]]; then debug_check_no_upgrade; fi
    upgrade_latest "${app_key}"
  fi
  if [[ "${release_stage}" == 'RC' && -n "${latest_rc}" && "${current%%-*}" == "${latest_rc%%-*}" ]]; then
    echo -e "$(date +%F-%T.%6N) | [${app_key}] Auto-upgrade path triggered for RC | versions_source=${versions_source} | current_base=${current%%-*} | latest_rc_base=${latest_rc%%-*}" >> "${eus_dir}/logs/upgrade-menu.log"
    if [[ "${app_key}" == "network" ]]; then debug_check_no_upgrade; fi
    upgrade_latest "${app_key}"
  fi
  while true; do
    header
    echo "  To what ${app_pretty} version would you like to update?"
    echo -e "  Currently your ${app_pretty} is on version ${GRAY_R}${current}${RESET}"
    echo -e "\n  Release stage is set to | ${GRAY_R}${release_stage_friendly}${RESET}\n\n"
    print_menu "${options[@]}"
    read -rp $'Your choice | \033[39m' UPGRADE_VERSION
    echo -e "$(date +%F-%T.%6N) | [${app_key}] User input received | raw_choice=${UPGRADE_VERSION} | options_count=${#options[@]} | options=${options[*]} | display_options=${display_options[*]}" >> "${eus_dir}/logs/upgrade-menu.log"
    if ! [[ "${UPGRADE_VERSION}" =~ ^[0-9]+$ ]]; then
      echo -e "$(date +%F-%T.%6N) | [${app_key}] Invalid input | raw_choice=${UPGRADE_VERSION}" >> "${eus_dir}/logs/upgrade-menu.log"
      header_red
      echo -e "${RED}#${RESET} Invalid input. Please enter a number."
      sleep 3
      continue
    fi
    if (( UPGRADE_VERSION < 1 || UPGRADE_VERSION > ${#options[@]} )); then
      echo -e "$(date +%F-%T.%6N) | [${app_key}] Choice out of range | raw_choice=${UPGRADE_VERSION} | valid_range=1-${#options[@]}" >> "${eus_dir}/logs/upgrade-menu.log"
      header_red
      echo -e "${RED}#${RESET} Choice out of range. Please select a valid option."
      sleep 3
      continue
    fi
    local upgrade_menu_choice="${options[$((UPGRADE_VERSION-1))]}"
    local upgrade_menu_display="${display_options[$((UPGRADE_VERSION-1))]}"
    echo -e "$(date +%F-%T.%6N) | [${app_key}] Resolved menu choice | index=${UPGRADE_VERSION} | selected=${upgrade_menu_choice} | selected_display=${upgrade_menu_display}" >> "${eus_dir}/logs/upgrade-menu.log"
    case "${upgrade_menu_choice}" in
      "Cancel")
        echo -e "$(date +%F-%T.%6N) | [${app_key}] Upgrade canceled by user" >> "${eus_dir}/logs/upgrade-menu.log"
        echo "Upgrade canceled."
        eus_exit 0
        ;;
      *)
        case "${app_key}" in
          network)
            echo -e "$(date +%F-%T.%6N) | [${app_key}] Starting upgrade flow | selected=${upgrade_menu_choice} | selected_display=${upgrade_menu_display} | current=${unifi}" >> "${eus_dir}/logs/upgrade-menu.log"
            upgrade_start network
            unifi_firmware_requirement
            if [[ "${unifi}" == "5.6.40" ]]; then
              echo -e "$(date +%F-%T.%6N) | [${app_key}] Special migration path triggered | from=${unifi} | forced_intermediate=5.6.42" >> "${eus_dir}/logs/upgrade-menu.log"
              application_version="5.6.42"
              application_upgrade_releases
              migration_check
            fi
            application_version="${upgrade_menu_choice}"
            echo -e "$(date +%F-%T.%6N) | [${app_key}] application_version set | application_version=${application_version}" >> "${eus_dir}/logs/upgrade-menu.log"
            application_upgrade_releases
            upgrade_finished network
            ;;
          uosserver)
            echo -e "$(date +%F-%T.%6N) | [${app_key}] Starting upgrade flow | selected=${upgrade_menu_choice} | selected_display=${upgrade_menu_display} | current=${uos_version}" >> "${eus_dir}/logs/upgrade-menu.log"
            upgrade_start uosserver
            uos_server_version="${upgrade_menu_choice}"
            echo -e "$(date +%F-%T.%6N) | [${app_key}] uos_server_version set | uos_server_version=${uos_server_version}" >> "${eus_dir}/logs/upgrade-menu.log"
            uos_server_upgrade_process
            upgrade_finished uosserver
            ;;
        esac
        ;;
    esac
    break
  done
}

if [[ "${perform_application_upgrade}" == 'true' ]]; then
  run_upgrade_menu_for network
fi

if [[ "${perform_uos_upgrade}" == 'true' ]]; then
  run_upgrade_menu_for uosserver
fi