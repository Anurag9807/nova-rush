Set-Location $PSScriptRoot
Remove-Item test\widget_test.dart -ErrorAction SilentlyContinue
flutter pub add shared_preferences dev:flutter_launcher_icons dev:flutter_native_splash
if ($LASTEXITCODE -ne 0) { Write-Host "pub add failed" -ForegroundColor Red; exit 1 }
dart run flutter_launcher_icons
dart run flutter_native_splash:create
flutter run
