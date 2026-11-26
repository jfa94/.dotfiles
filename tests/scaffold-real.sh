#!/usr/bin/env bash
# Opt-in end-to-end scaffold check with real pnpm (needs network, ~1 min):
#   SCAFFOLD_REAL=1 bash tests/scaffold-real.sh
# Scaffolds each stack, adds sources and a globals-style test, runs the quality
# scripts, then proves the frontend boundaries rule rejects components -> services.
set -euo pipefail

if [[ "${SCAFFOLD_REAL:-}" != 1 ]]; then
  echo "SKIP scaffold-real: set SCAFFOLD_REAL=1 to run (real pnpm, needs network)"
  exit 0
fi

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL scaffold-real: $*" >&2; exit 1; }

# One file per layer, chained along allowed edges, fully covered by one test.
frontend_sources() {
  local s=$1/src
  mkdir -p "$s"/{app,components,hooks,services,domain,lib,types,utils,config}
  printf '%s\n' 'export interface User {' '    name: string' '}' > "$s/types/user.ts"
  cat > "$s/config/app.ts" <<'EOF'
import type {User} from '@/types/user'

export const DEFAULT_USER: User = {name: 'ada'}
EOF
  cat > "$s/utils/format.ts" <<'EOF'
import type {User} from '@/types/user'

export const formatUser = (user: User): string => user.name.toUpperCase()
EOF
  cat > "$s/domain/greet.ts" <<'EOF'
import type {User} from '@/types/user'
import {formatUser} from '@/utils/format'

export const greet = (user: User): string => `hi ${formatUser(user)}`
EOF
  cat > "$s/lib/store.ts" <<'EOF'
import {DEFAULT_USER} from '@/config/app'
import type {User} from '@/types/user'

export const loadUser = (): User => DEFAULT_USER
EOF
  cat > "$s/services/greeting.ts" <<'EOF'
import {greet} from '@/domain/greet'
import {loadUser} from '@/lib/store'

export const greeting = (): string => greet(loadUser())
EOF
  cat > "$s/hooks/useGreeting.ts" <<'EOF'
import {greeting} from '@/services/greeting'

export const useGreeting = (): string => greeting()
EOF
  cat > "$s/components/Greeting.tsx" <<'EOF'
import {useGreeting} from '@/hooks/useGreeting'

export const Greeting = (): string => useGreeting()
EOF
  cat > "$s/app/page.ts" <<'EOF'
import {Greeting} from '@/components/Greeting'

export const page = (): string => Greeting()
EOF
  cat > "$s/app/page.test.ts" <<'EOF'
import {page} from '@/app/page'

describe('page', () => {
    it('greets the default user', () => {
        expect(page()).toBe('hi ADA')
    })
})
EOF
}

node_sources() {
  mkdir -p "$1/src"
  cat > "$1/src/math.ts" <<'EOF'
export const double = (n: number): number => n * 2
EOF
  cat > "$1/src/math.test.ts" <<'EOF'
import {double} from './math.js'

describe('double', () => {
    it('doubles', () => {
        expect(double(2)).toBe(4)
    })
})
EOF
}

for stack in frontend node; do
  dir="$WORK/$stack"
  mkdir -p "$dir"
  CONFIGURE_MODE=replace bash "$ROOT/ts/configure.sh" "$stack" "$dir" > "$WORK/$stack.log" 2>&1 \
    || { cat "$WORK/$stack.log" >&2; fail "$stack: configure.sh failed"; }
  "${stack}_sources" "$dir"
  for script in typecheck lint format:check test deps:validate; do
    pnpm --dir "$dir" run "$script" > "$WORK/$stack-$script.log" 2>&1 \
      || { cat "$WORK/$stack-$script.log" >&2; fail "$stack: pnpm $script failed"; }
  done
  echo "ok $stack: typecheck lint format:check test deps:validate"
done

# Boundaries must reject a components -> services import.
cat > "$WORK/frontend/src/components/Bad.tsx" <<'EOF'
import {greeting} from '@/services/greeting'

export const Bad = (): string => greeting()
EOF
if pnpm --dir "$WORK/frontend" run lint > "$WORK/bad.log" 2>&1; then
  fail "frontend: components -> services import passed lint"
fi
grep -q 'boundaries/dependencies' "$WORK/bad.log" || { cat "$WORK/bad.log" >&2; fail "frontend: lint failed without boundaries/dependencies"; }
echo "ok frontend: components -> services rejected by boundaries/dependencies"
echo "scaffold-real: passed"
