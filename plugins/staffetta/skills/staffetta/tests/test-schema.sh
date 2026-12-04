#!/usr/bin/env bash
# Test of scripts/clean-schema.py on a fake repo (no host, no DB).
set -u
. "$(dirname "$0")/bench.sh"
R="$SK/scripts/clean-schema.py"
T="$(mktemp -d)"; BENCHES="$T"; trap 'rm -rf $BENCHES' EXIT
same() {  # same <got> <expected>
  [ "$1" = "$2" ] || { echo "  got:      $1"; echo "  expected: $2"; return 1; }
}
git -C "$T" init -q; mkdir -p "$T/api/db"
cat > "$T/api/db/schema.rb" <<'S'
ActiveRecord::Schema[8.1].define(version: 2026_11_25_130000) do
  create_table "users" do |t|
    t.string "role"
    t.check_constraint "role::text = ANY (ARRAY['user'::character varying, 'admin'::character varying]::text[])", name: "users_role_check"
    t.check_constraint "kind::text = ANY (ARRAY['a'::character varying, 'b'::character varying]::text[])", name: "users_kind_check"
  end
end
S
git -C "$T" add -A; git -C "$T" -c user.name=p -c user.email=p@p commit -qm base
BASE="$(git -C "$T" rev-parse HEAD)"
# db:migrate: new version, new column, casts rewritten; the kind constraint really changes (one more value)
cat > "$T/api/db/schema.rb" <<'S'
ActiveRecord::Schema[8.1].define(version: 2026_12_02_000000) do
  create_table "users" do |t|
    t.string "role"
    t.datetime "deleted_at"
    t.check_constraint "role::text = ANY (ARRAY['user'::character varying::text, 'admin'::character varying::text])", name: "users_role_check"
    t.check_constraint "kind::text = ANY (ARRAY['a'::character varying::text, 'b'::character varying::text, 'c'::character varying::text])", name: "users_kind_check"
  end
end
S
check "message" same "$(python3 -I "$R" "$T" "$BASE")" "api/db/schema.rb: 1 noise lines restored"
check "only the real change is left" same "$(git -C "$T" diff -U0 "$BASE" | grep -c '^[+-] ')" 3
check "role constraint as before" same "$(grep -c "'admin'::character varying\]::text\[\]" "$T/api/db/schema.rb")" 1
check "changed kind constraint stays" same "$(grep -c "'c'::character varying::text" "$T/api/db/schema.rb")" 1
check "second time: nothing" same "$(python3 -I "$R" "$T" "$BASE")" ""
end_test test-schema
