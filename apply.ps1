Set-Location $PSScriptRoot
function Edit($file, $pattern, $new) {
  if (Test-Path $file) {
    $full = (Resolve-Path $file).Path
    $text = [IO.File]::ReadAllText($full) -replace $pattern, $new
    [IO.File]::WriteAllText($full, $text)
  }
}
Edit "android\app\src\main\AndroidManifest.xml" 'android:label="[^"]*"' 'android:label="Metro Dash"'
Edit "ios\Runner\Info.plist" '(<key>CFBundleDisplayName</key>\s*<string>)[^<]*' '${1}Metro Dash'
flutter pub get
flutter run
