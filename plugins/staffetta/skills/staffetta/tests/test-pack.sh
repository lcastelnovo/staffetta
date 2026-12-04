#!/usr/bin/env bash
# Test of context-pack.py: stack, terms, candidates, neighbours and signature map on fake repos,
# one per stack, with no model and no host.
set -u
. "$(dirname "$0")/bench.sh"
PK="$SK/scripts/context-pack.py"
TMP="$(mktemp -d)"; BENCHES="${BENCHES:-} $TMP"; trap 'rm -rf $BENCHES' EXIT

new_repo() {  # new_repo <name>: empty repo in $TMP/<name>, prints the path
  local r="$TMP/$1"; mkdir -p "$r"; echo "$r"
}
f() {  # f <repo> <path> <content>
  mkdir -p "$(dirname "$1/$2")"; printf '%b' "$3" > "$1/$2"
}
pack() {  # pack <repo> <brief text>: JSON in $TMP/out.json
  printf '%s\n' "$2" > "$TMP/brief.md"
  python3 -I "$PK" "$1" "$TMP/brief.md" > "$TMP/out.json" 2> "$TMP/err.txt"
}
j() {  # j <python expression on d>: exit 0 if true
  python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if ($1) else 1)" "$TMP/out.json"
}

# --- rails
R="$(new_repo rails)"
f "$R" Gemfile 'source "https://rubygems.org"\ngem "rails"\n'
f "$R" app/models/report.rb 'class Report < ApplicationRecord\n  def thumbnail_url\n  end\nend\n'
f "$R" app/controllers/v1/reports_controller.rb 'class V1::ReportsController < ApplicationController\n  def index\n  end\nend\n'
f "$R" spec/requests/v1/reports_spec.rb 'describe "reports" do\nend\n'
f "$R" spec/factories/reports.rb 'FactoryBot.define do\n  factory :report do\n  end\nend\n'
pack "$R" 'Add `thumbnail_url` to `Report`.'
check "rails: stack" j 'd["stack"] == [["rails", "."]]'
check "rails: model among the candidates" j '"app/models/report.rb" in d["candidates"]'
check "rails: factory among the candidates (neighbour)" j '"spec/factories/reports.rb" in d["candidates"]'
check "rails: map with def thumbnail_url" j '"def thumbnail_url" in d["map"]'
f "$R" docs/superpowers/plans/plan.md 'Add `thumbnail_url` to `Report`, `Report`, `thumbnail_url`.\n'
pack "$R" 'Add `thumbnail_url` to `Report`.'
check "rails: no superpowers plans among the candidates" j '"docs/superpowers/plans/plan.md" not in d["candidates"]'
f "$R" spec/requests/v1/reports_spec.rb 'describe "reports" do\n  path "/v1/reports" do\n    get "list" do\n      let(:report) { create(:report) }\n      it "works" do\n      end\n    end\n  end\nend\n'
f "$R" config/routes.rb 'Rails.application.routes.draw do\n  namespace :v1 do\n    resources :reports\n    get "users/me", to: "users#me"\n  end\nend\n'
f "$R" .claude/skills/x/ref.md 'Report thumbnail_url Report thumbnail_url\n'
f "$R" README.md 'Report thumbnail_url\n'
pack "$R" 'Add `thumbnail_url` to `Report` in `config/routes.rb`.'
check "rails: signatures of the spec (path, get, it)" j '"2: path \"/v1/reports\" do" in d["map"] and "5: it \"works\" do" in d["map"]'
check "rails: signatures of routes.rb" j '"3: resources :reports" in d["map"] and "4: get \"users/me\"" in d["map"]'
check "rails: no dot folders" j '".claude/skills/x/ref.md" not in d["candidates"]'
check "rails: README after the model" j 'd["candidates"].index("app/models/report.rb") < d["candidates"].index("README.md")'

# --- monorepo rails + flutter
R="$(new_repo monorepo)"
f "$R" api/Gemfile 'gem "rails"\n'
f "$R" mobile-app/pubspec.yaml 'name: app\n'
f "$R" mobile-app/lib/profile/profile_screen.dart 'class ProfileScreen extends StatelessWidget {\n  Widget build(BuildContext context) => Text("x");\n}\n'
f "$R" mobile-app/test/profile/profile_screen_test.dart 'void main() {\n  group("profile", () {\n    testWidgets("shows nickname", (tester) async {});\n  });\n}\n'
pack "$R" 'Show the nickname in `ProfileScreen`.'
check "monorepo: rails in api" j '["rails", "api"] in d["stack"]'
check "monorepo: flutter in mobile-app" j '["flutter", "mobile-app"] in d["stack"]'
check "monorepo: dart test among the candidates" j '"mobile-app/test/profile/profile_screen_test.dart" in d["candidates"]'
check "monorepo: signatures of the dart test (group, testWidgets)" j '"group(" in d["map"] and "testWidgets(" in d["map"]'

# --- angular
R="$(new_repo angular)"
f "$R" angular.json '{}\n'
f "$R" package.json '{"dependencies": {"@angular/core": "^20.0.0"}}\n'
f "$R" src/app/user/user.component.ts 'export class UserComponent {\n  load(): void {}\n}\n'
f "$R" src/app/user/user.component.html '<p>user</p>\n'
f "$R" src/app/user/user.component.spec.ts 'describe("x", () => {});\n'
f "$R" src/app/user/user.service.ts 'export class UserService {}\n'
pack "$R" 'Add a button to `UserComponent`.'
check "angular: stack" j 'd["stack"] == [["angular", "."]]'
check "angular: spec among the candidates" j '"src/app/user/user.component.spec.ts" in d["candidates"]'
check "angular: service among the candidates" j '"src/app/user/user.service.ts" in d["candidates"]'

# --- react
R="$(new_repo react)"
f "$R" package.json '{"dependencies": {"react": "^19.0.0"}}\n'
f "$R" src/Profile.tsx 'export function Profile() {\n  return null;\n}\n'
f "$R" src/Profile.test.tsx 'test("x", () => {});\n'
pack "$R" 'Change the title in `Profile`.'
check "react: stack" j 'd["stack"] == [["react", "."]]'
check "react: test among the candidates" j '"src/Profile.test.tsx" in d["candidates"]'

# --- fastapi
R="$(new_repo fastapi)"
f "$R" pyproject.toml '[project]\ndependencies = ["fastapi"]\n'
f "$R" app/routers/users.py '@router.get("/accounts/me")\ndef read_me():\n    pass\n'
f "$R" app/schemas/users.py 'class UserOut(BaseModel):\n    pass\n'
f "$R" tests/test_users.py 'def test_me():\n    pass\n'
pack "$R" 'Return the nickname from `/accounts/me`.'
check "fastapi: stack" j 'd["stack"] == [["fastapi", "."]]'
check "fastapi: test among the candidates" j '"tests/test_users.py" in d["candidates"]'
check "fastapi: map with @router.get" j '"@router.get" in d["map"]'

# --- go
R="$(new_repo go)"
f "$R" go.mod 'module example.com/x\n'
f "$R" internal/user/user.go 'package user\n\nfunc GetUser() {}\n'
f "$R" internal/user/user_test.go 'package user\n'
pack "$R" 'Fix `GetUser`.'
check "go: stack" j 'd["stack"] == [["go", "."]]'
check "go: test among the candidates" j '"internal/user/user_test.go" in d["candidates"]'

# --- rust
R="$(new_repo rust)"
f "$R" Cargo.toml '[package]\nname = "x"\n'
f "$R" src/user.rs 'pub fn get_user() {}\n'
f "$R" tests/user.rs 'fn t() {}\n'
pack "$R" 'Fix `get_user`.'
check "rust: stack" j 'd["stack"] == [["rust", "."]]'
check "rust: tests/user.rs among the candidates" j '"tests/user.rs" in d["candidates"]'
check "rust: map with pub fn get_user" j '"pub fn get_user" in d["map"]'

# --- excluded
R="$(new_repo excluded)"
f "$R" package.json '{"dependencies": {"react": "^19.0.0"}}\n'
f "$R" src/Widget.tsx 'export function WidgetPanel() {}\n'
f "$R" package-lock.json '{"WidgetPanel": 1}\n'
f "$R" public/app.min.js 'var WidgetPanel=1;\n'
printf 'WidgetPanel\x00\x01\x02' > "$R/public/logo.png"
pack "$R" 'Fix `WidgetPanel`.'
check "excluded: no lock files" j '"package-lock.json" not in d["candidates"]'
check "excluded: no minified files" j '"public/app.min.js" not in d["candidates"]'
check "excluded: no binaries" j '"public/logo.png" not in d["candidates"]'
check "excluded: the source stays" j '"src/Widget.tsx" in d["candidates"]'

# --- generic
R="$(new_repo generic)"
f "$R" src/foo.txt 'the magic_frobnicator runs\n'
pack "$R" 'Change `magic_frobnicator`.'
check "generic: empty stack" j 'd["stack"] == []'
check "generic: file among the candidates" j '"src/foo.txt" in d["candidates"]'

# --- empty: brief without terms
pack "$R" 'Do something.'
check "empty: valid JSON with no candidates" j 'd["candidates"] == []'

# --- libraries: gem named in the brief and present in the lockfile
R="$(new_repo libraries)"
f "$R" Gemfile 'gem "rails"\ngem "auth_gem"\n'
f "$R" Gemfile.lock 'GEM\n  specs:\n    auth_gem (1.2.0)\n'
mkdir -p "$TMP/bin"
printf '#!/bin/sh\n[ "$1" = show ] && echo /tmp/gem/$2\n' > "$TMP/bin/bundle"; chmod +x "$TMP/bin/bundle"
printf 'Use `auth_gem` for the logout.\n' > "$TMP/brief.md"
PATH="$TMP/bin:$PATH" python3 -I "$PK" "$R" "$TMP/brief.md" > "$TMP/out.json" 2> "$TMP/err.txt"
check "libraries: gem_dirs from the gem in the brief" j '"/tmp/gem/auth_gem" in d["libraries"]["gem_dirs"]'

# --- open stdin (inside task-cycle.sh): rg must not read stdin
R="$TMP/rails"
printf 'Add `thumbnail_url` to `Report`.\n' > "$TMP/brief.md"
STARTED=$SECONDS
timeout 15 python3 -I "$PK" "$R" "$TMP/brief.md" < <(sleep 30) > "$TMP/out.json" 2> "$TMP/err.txt"
check "open stdin: ends without waiting for stdin" [ $((SECONDS - STARTED)) -lt 15 ]
check "open stdin: model among the candidates" j '"app/models/report.rb" in d["candidates"]'

end_test test-pack
