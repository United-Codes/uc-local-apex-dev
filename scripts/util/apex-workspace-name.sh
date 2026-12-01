#!/usr/bin/env bash
# Usage: apex-workspace-name.sh <workspace_export.sql>
# Print the workspace name of an APEX workspace export (backups/.../apex/<schema>/w<id>.sql).
#
# The export creates the workspace with
#   wwv_flow_imp_workspace.create_workspace(p_id=>..., p_name=>'NAME', p_primary_schema=>...)
# The p_name argument is the only place that holds the name. The file name holds
# the workspace id, not the name. Print nothing if the file has no such call.

awk '
  /create_workspace[[:space:]]*\(/ { inws = 1 }
  inws && match($0, /(^|[^A-Za-z_])p_name[[:space:]]*=>[[:space:]]*'"'"'([^'"'"']|'"''"')*'"'"'/) {
    s = substr($0, RSTART, RLENGTH)
    sub(/^[^=]*=>[[:space:]]*'"'"'/, "", s)
    sub(/'"'"'$/, "", s)
    gsub(/'"''"'/, "'"'"'", s)
    print s
    exit
  }
' "$1"
