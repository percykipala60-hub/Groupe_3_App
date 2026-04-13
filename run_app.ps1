$env:FIREBASE_CPP_SDK_DIR = "$PSScriptRoot\firebase_sdk\firebase_cpp_sdk"
Write-Host "--------------------------------------------------------"
Write-Host "Firebase SDK Path: $env:FIREBASE_CPP_SDK_DIR"
Write-Host "Lancement de l'application Drone Monitoring..."
Write-Host "--------------------------------------------------------"
flutter run -d windows
