#!/usr/bin/env bash
# Сборка и запуск тестов проекта на FUN через Bob и dmengine (редактор не нужен). Подробно: tools/test/README.md
#
#   scripts/fun.sh test/run unit                  unit-тесты (tests/unit.settings, bootstrap - своя коллекция)
#   scripts/fun.sh test/run autotest [names]      тестовый режим игры (tests/autotest.settings); names - сценарии
#                                                 через запятую, по умолчанию быстрые (без slow = true), all - все
#   scripts/fun.sh test/run all                   unit + быстрые сценарии
#   scripts/fun.sh test/run full                  unit + все сценарии (перед коммитом)
#   scripts/fun.sh test/run android [names]       тестовый режим на подключенном Android (adb, arm64), отдельный
#                                                 пакет из tests/android.settings: обычная игра не трогается
#
# Всегда: звук выключен ([sound] gain = 0), окно движка на macOS не забирает фокус (no_focus.m).
# Переменные окружения:
#   TEST_TIMEOUT  лимит на запуск движка в секундах (по умолчанию 900)
#   TEST_WINDOW   размер окна для сценариев, которые его учитывают (--config=autotest.window=WxH)
#   TEXTURE_COMPRESSION=1  собрать со сжатием текстур, как сборки для магазинов
#   AUTOTEST_EXTRA  доп. строки секции [autotest] сборки android (например, video_lang = ru)
#   ANDROID_SERIAL  устройство, если подключено несколько (стандартная переменная adb)
#   FUN_BOB       команда запуска Bob (по умолчанию scripts/bob.sh проекта)
#
# Код выхода 0 - все тесты прошли. Логи: build/test/<suite>/run.log, bob.log

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${FUN_PROJECT_ROOT:-$(pwd)}"
TESTS="tests"
TEST_TIMEOUT="${TEST_TIMEOUT:-900}"
OUT="$ROOT/build/test"
BOB="${FUN_BOB:-$ROOT/scripts/bob.sh}"

usage() {
	sed -n '2,21p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
	exit 2
}

# ini_get <file> <section> <key> - значение ключа (последнее вхождение), пусто если нет
ini_get() {
	[ -f "$1" ] || return 0
	awk -v sec="[$2]" -v key="$3" '
		function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
		/^[ \t]*[;#]/ { next }
		/^[ \t]*\[/ { cur = trim($0); next }
		cur == sec {
			i = index($0, "=")
			if (i > 0 && trim(substr($0, 1, i - 1)) == key) val = trim(substr($0, i + 1))
		}
		END { print val }
	' "$1"
}

if [ "$(uname -m)" = "arm64" ]; then
	PLATFORM="arm64-macos"
	ENGINE_DIR="arm64-osx"
else
	PLATFORM="x86_64-macos"
	ENGINE_DIR="x86_64-osx"
fi

# Звук в тестах выключен всегда: и на macOS (аргумент движку), и на Android (настройка сборки)
SOUND_OFF_ARG="--config=sound.gain=0"

# build <suite>: собрать проект с tests/<suite>.settings в build/test/<suite>
build() {
	local suite="$1"
	echo "== build $suite"
	[ -f "$ROOT/$TESTS/$suite.settings" ] || { echo "== нет $TESTS/$suite.settings"; return 1; }
	mkdir -p "$OUT/$suite"
	(cd "$ROOT" && "$BOB" \
		--settings "$TESTS/$suite.settings" \
		--output "build/test/$suite/default" \
		--platform "$PLATFORM" \
		--variant debug \
		${TEXTURE_COMPRESSION:+--texture-compression} \
		resolve build) > "$OUT/$suite/bob.log" 2>&1 || {
		tail -40 "$OUT/$suite/bob.log"
		echo "== build $suite FAILED (log: build/test/$suite/bob.log)"
		return 1
	}
}

# Библиотека, которая не дает окну движка забрать фокус. Без clang - пусто (запуск как обычно)
no_focus_lib() {
	local lib="$OUT/no_focus.dylib"
	if [ ! -f "$lib" ] || [ "$HERE/no_focus.m" -nt "$lib" ]; then
		mkdir -p "$OUT"
		clang -dynamiclib -framework AppKit -o "$lib" "$HERE/no_focus.m" 2> /dev/null || rm -f "$lib"
	fi
	[ -f "$lib" ] && echo "$lib" || true
}

# run <suite> [engine args...]: запустить собранный движок без фокуса и без звука, вывод в build/test/<suite>/run.log
run() {
	local suite="$1"
	shift
	# Движок (с нативными расширениями, собран сервером сборки) Bob кладет в общий build/<platform>:
	# он одинаковый для всех наборов, отличается только game.projectc
	local engine="$ROOT/build/$ENGINE_DIR/dmengine"
	if [ ! -f "$engine" ]; then
		echo "== engine not found: build/$ENGINE_DIR/dmengine"
		return 1
	fi
	chmod +x "$engine"
	local no_focus
	no_focus="$(no_focus_lib)"
	[ -n "$no_focus" ] || echo "== clang не найден: окно движка заберет фокус"
	echo "== run $suite"
	local code=0
	# perl alarm - замена timeout, которого нет в macOS. DYLD_* ставит сам perl: SIP вычищает их у системных программ
	(cd "$ROOT" && NO_FOCUS="$no_focus" perl -e '$ENV{DYLD_INSERT_LIBRARIES} = $ENV{NO_FOCUS} if $ENV{NO_FOCUS};
		alarm shift; exec @ARGV' "$TEST_TIMEOUT" \
		"$engine" "$SOUND_OFF_ARG" "$@" "build/test/$suite/default/game.projectc") > "$OUT/$suite/run.log" 2>&1 || code=$?
	return $code
}

unit() {
	build unit || return 1
	local code=0
	run unit || code=$?
	local log="$OUT/unit/run.log"
	if ! grep -q 'UNIT SUMMARY' "$log"; then
		[ $code -eq 0 ] && code=1
		tail -30 "$log"
	fi
	grep 'UNIT ' "$log" | sed 's/^DEBUG:SCRIPT: //' || true
	echo "== unit: $([ $code -eq 0 ] && echo PASS || echo "FAIL (exit $code)")"
	return $code
}

autotest() {
	local names="${1:-}"
	build autotest || return 1
	# Чистое сохранение на каждый прогон: папка [saver] save_folder тестовой сборки
	local save_folder
	save_folder="$(ini_get "$ROOT/$TESTS/autotest.settings" saver save_folder)"
	if [ -n "$save_folder" ]; then
		rm -rf "$HOME/Library/Application Support/$save_folder"
	else
		echo "== в $TESTS/autotest.settings нет [saver] save_folder: сохранение не сбрасывается"
	fi
	local code=0
	local extra_args=()
	if [ -n "${TEST_WINDOW:-}" ]; then
		extra_args=("--config=autotest.window=$TEST_WINDOW")
		echo "== window $TEST_WINDOW"
	fi
	run autotest "--config=autotest.scenario=$names" ${extra_args[@]+"${extra_args[@]}"} || code=$?
	local log="$OUT/autotest/run.log"
	if ! grep -q 'AUTOTEST SUMMARY' "$log"; then
		[ $code -eq 0 ] && code=1
		tail -30 "$log"
	fi
	grep -E 'AUTOTEST |ERROR' "$log" | sed 's/^DEBUG:SCRIPT: //' || true
	echo "== autotest: $([ $code -eq 0 ] && echo PASS || echo "FAIL (exit $code)")"
	return $code
}

check_device() {
	command -v adb > /dev/null || { echo "== adb not found"; return 1; }
	[ "$(adb get-state 2> /dev/null)" = "device" ] || { echo "== no Android device (adb devices)"; return 1; }
}

# android [names]: тестовый режим на подключенном Android-устройстве
android() {
	local names="${1:-}"
	local dir="$OUT/android"
	local log="$dir/logcat.log"
	local package save_name
	package="$(ini_get "$ROOT/$TESTS/android.settings" android package)"
	[ -n "$package" ] || { echo "== нет [android] package в $TESTS/android.settings (отдельный пакет тестовой сборки)"; return 1; }
	save_name="$(ini_get "$ROOT/$TESTS/autotest.settings" saver save_name)"
	check_device || return 1

	echo "== build android"
	mkdir -p "$dir"
	# На устройство аргументы движку не передать, поэтому фильтр сценариев и выключенный звук задаем при сборке
	printf '[autotest]\nscenario = %s\n%s\n\n[sound]\ngain = 0\n' "$names" "${AUTOTEST_EXTRA:-}" > "$dir/filter.settings"
	# Bob не кладет бандл внутрь своей папки сборки, поэтому APK - в dist/
	rm -rf "$ROOT/dist/test-android"
	(cd "$ROOT" && "$BOB" \
		--settings "$TESTS/autotest.settings" \
		--settings "$TESTS/android.settings" \
		--settings "build/test/android/filter.settings" \
		--output "build/test/android/default" \
		--platform arm64-android --architectures arm64-android \
		--variant debug --archive --texture-compression --bundle-format apk \
		--bundle-output "dist/test-android" \
		resolve build bundle) > "$dir/bob.log" 2>&1 || {
		tail -40 "$dir/bob.log"
		echo "== build android FAILED (log: build/test/android/bob.log)"
		return 1
	}
	local apk
	apk="$(find "$ROOT/dist/test-android" -name '*.apk' | head -1)"

	# Обновление без удаления: на MIUI установка нового пакета каждый раз требует подтверждения на телефоне
	echo "== install $(basename "$apk")"
	adb install -r "$apk" > "$dir/install.log" 2>&1 || {
		cat "$dir/install.log"
		if grep -q INSTALL_FAILED_USER_RESTRICTED "$dir/install.log"; then
			echo "== подтверди установку на телефоне или включи «Установка через USB» в настройках разработчика"
		fi
		echo "== install FAILED"
		return 1
	}
	# Чистое сохранение на каждый прогон (run-as работает для debug-сборок; pm clear на MIUI требует разрешения)
	adb shell am force-stop "$package"
	if [ -n "$save_name" ]; then
		adb shell run-as "$package" find . -name "$save_name" -delete > /dev/null 2>&1 || true
	else
		echo "== в $TESTS/autotest.settings нет [saver] save_name: сохранение не сбрасывается"
	fi
	adb logcat -c

	echo "== run on $(adb shell getprop ro.product.model | tr -d '\r')"
	adb shell monkey -p "$package" -c android.intent.category.LAUNCHER 1 > /dev/null 2>&1
	local deadline=$(( $(date +%s) + TEST_TIMEOUT ))
	local is_finished=0
	while [ "$(date +%s)" -lt "$deadline" ]; do
		adb logcat -d -s 'defold:*' > "$log"
		if grep -q 'AUTOTEST SUMMARY' "$log"; then
			is_finished=1
			break
		fi
		# Приложение упало или закрылось до конца прогона
		if [ -z "$(adb shell pidof "$package" | tr -d '\r')" ] && grep -q 'AUTOTEST RUN' "$log"; then
			sleep 1
			adb logcat -d -s 'defold:*' > "$log"
			grep -q 'AUTOTEST SUMMARY' "$log" && is_finished=1
			break
		fi
		sleep 1
	done
	adb shell am force-stop "$package"
	# Полный logcat (с падениями движка) - рядом
	adb logcat -d > "$dir/logcat_full.log"

	grep -E 'AUTOTEST |ERROR' "$log" | sed -E 's/^.*(DEBUG:SCRIPT: |defold  *: )//' || true
	local code=0
	if [ $is_finished -eq 0 ]; then
		echo "== no AUTOTEST SUMMARY (timeout or crash), log: build/test/android/logcat_full.log"
		code=1
	elif ! grep -q 'AUTOTEST SUMMARY passed=[1-9][0-9]* failed=0' "$log"; then
		code=1
	fi
	echo "== android: $([ $code -eq 0 ] && echo PASS || echo FAIL)"
	return $code
}

[ -x "$BOB" ] || [ -n "${FUN_BOB:-}" ] || { echo "== нет $BOB: проекту нужен scripts/bob.sh (или FUN_BOB)"; exit 1; }

case "${1:-}" in
	unit) unit ;;
	autotest) autotest "${2:-}" ;;
	android) android "${2:-}" ;;
	all | full)
		code=0
		unit || code=1
		autotest "$([ "$1" = full ] && echo all)" || code=1
		exit $code
		;;
	*) usage ;;
esac
