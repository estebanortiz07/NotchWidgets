#!/bin/zsh
# Compila NotchWidgets (la app y los widgets de escritorio) y crea build/NotchWidgets.app.
# Necesita Xcode. Los widgets solo comparten datos con la app si hay una identidad de firma
# "Apple Development" (gratis: Xcode › Ajustes › Cuentas).
set -e
cd "$(dirname "$0")"
unset SDKROOT
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}

APP=build/NotchWidgets.app
IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
GROUP=""
if [ -n "$IDENTITY" ]; then
  TEAM=$(security find-certificate -a -Z -p -c "Apple Development" | awk -v id="$IDENTITY" '/SHA-1/ {on = ($3 == id)} on' \
    | openssl x509 -noout -subject -nameopt multiline | awk -F' = ' '/organizationalUnitName/ {print $2; exit}')
  GROUP="$TEAM.local.notchwidgets"
fi

xcodebuild -project NotchWidgets.xcodeproj -scheme NotchWidgets -configuration Release \
  -derivedDataPath build/dd -destination "platform=macOS,arch=$(uname -m)" -quiet \
  CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES NW_APP_GROUP="$GROUP" build

rm -rf "$APP"
ditto build/dd/Build/Products/Release/NotchWidgets.app "$APP"

# Sin los nombres internos del código: pesa la mitad y se carga antes.
strip -rSTx "$APP/Contents/MacOS/NotchWidgets" "$APP/Contents/PlugIns/NotchWidgetsExtension.appex/Contents/MacOS/NotchWidgetsExtension"

# Se firma a mano para no necesitar un perfil de Apple: los widgets, aislados (obligatorio) y con
# la carpeta de grupo; la app, solo con la carpeta de grupo.
entitlements() {   # archivo, aislada (sí/no)
  rm -f "$1"
  plutil -create xml1 "$1"
  [ "$2" = "sí" ] && /usr/libexec/PlistBuddy -c "Add :com.apple.security.app-sandbox bool true" "$1" >/dev/null
  if [ -n "$GROUP" ]; then
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" \
      -c "Add :com.apple.security.application-groups:0 string $GROUP" "$1" >/dev/null
  fi
  return 0
}
entitlements build/widgets.entitlements sí
entitlements build/app.entitlements no
codesign --force --sign "${IDENTITY:--}" --entitlements build/widgets.entitlements "$APP/Contents/PlugIns/NotchWidgetsExtension.appex"
codesign --force --sign "${IDENTITY:--}" --entitlements build/app.entitlements "$APP"
echo "Listo: $APP"
