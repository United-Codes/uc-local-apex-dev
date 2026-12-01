#!/usr/bin/env bash
# desc: Unlock and unexpire DB and APEX/ORDS accounts (fixes "Account Is Locked")

set -e

source ./scripts/util/load_env.sh
source ./scripts/util/apex-installed.sh

# The workspace part needs APEX. Without APEX the account part still runs.
APEX_BLOCK=""
if apex_installed; then
  APEX_BLOCK=$(cat <<'APEXSQL'
declare
  l_workspace_id number;
begin
  for ws in (select workspace from apex_workspaces) 
  loop
    begin
      l_workspace_id := apex_util.find_security_group_id (p_workspace => ws.workspace);
      apex_util.set_security_group_id (p_security_group_id => l_workspace_id);
      
      for c1 in (select user_name from apex_workspace_apex_users where workspace_id = l_workspace_id) loop
        begin
          apex_util.unexpire_workspace_account(p_user_name => c1.user_name);
        exception
          when others then
            dbms_output.put_line('Error unexpiring account ' || c1.user_name || ' in workspace ' || ws.workspace || ': ' || sqlerrm);
        end;
      end loop;

    exception
      when others then
        dbms_output.put_line('Error setting workspace ' || ws.workspace || ': ' || sqlerrm);
    end;
  end loop;
end;
/
APEXSQL
)
else
  echo "Note: APEX is not installed. Skipping the APEX workspace accounts."
fi

# -S hides the SQLcl banner, "feedback off" hides the "PL/SQL procedure
# successfully completed" lines. Each account and each failure still gets a line.
sql -S -name "$DB_CONN_NAME" <<SQL
set serveroutput on feedback off

DECLARE
  l_unexpire_command VARCHAR2(4000);
BEGIN
  BEGIN
    EXECUTE IMMEDIATE 'ALTER USER APEX_PUBLIC_USER ACCOUNT UNLOCK';
  EXCEPTION
    WHEN OTHERS THEN
      -- ORA-01918: the user does not exist because APEX is not installed
      IF SQLCODE != -1918 THEN
        RAISE;
      END IF;
  END;

  -- re-applying the stored password hash clears the expiry state without
  -- changing the password
  FOR acc IN (
    SELECT u.username, s.spare4, s.password
      FROM sys.dba_users u
      JOIN sys.user$ s ON s.name = u.username
     WHERE u.username = 'APEX_PUBLIC_USER'
        OR (u.oracle_maintained = 'N' AND u.account_status LIKE '%EXPIRED%')
  ) LOOP
    BEGIN
      l_unexpire_command := 'alter user "' || acc.username || q'<" identified by values '>'
        || acc.spare4 || ';' || acc.password || q'<'>';
      EXECUTE IMMEDIATE l_unexpire_command;
      dbms_output.put_line('Unexpired DB account ' || acc.username);
    EXCEPTION
      WHEN OTHERS THEN
        dbms_output.put_line('Error unexpiring DB account ' || acc.username || ': ' || sqlerrm);
    END;
  END LOOP;
END;
/


$APEX_BLOCK
SQL

echo "Unexpired DB accounts (incl. APEX_PUBLIC_USER) and APEX workspace accounts."
