#!/usr/bin/env bash
# Defines validate_instance_name and validate_port_offset. Source this file, do not run it.
# setup.sh and new-instance.sh share these checks, so both refuse the same values.

# validate_instance_name NAME — the name ends up in container, volume and SQLcl
# connection names, so keep it to lowercase letters, digits and dashes. The 30
# character limit keeps the derived names (for example "<name>-ords") well
# inside the engine limits.
validate_instance_name() {
  if ! [[ "$1" =~ ^[a-z][a-z0-9-]{0,29}$ ]]; then
    echo "Error: invalid --name '$1'. Use a-z, 0-9 and -, start with a letter, 30 characters at most." >&2
    return 1
  fi
}

# validate_port_offset VALUE — sets PORT_OFFSET to the number without leading
# zeros. 10# forces base 10, so a value like 010 is not read as octal.
validate_port_offset() {
  if ! [[ "$1" =~ ^[0-9]{1,4}$ ]] || [ $((10#$1)) -gt 1000 ]; then
    echo "Error: invalid --port-offset '$1'. Use an integer from 0 to 1000." >&2
    return 1
  fi
  # shellcheck disable=SC2034 # output variable, the sourcing script reads it
  PORT_OFFSET=$((10#$1))
}
