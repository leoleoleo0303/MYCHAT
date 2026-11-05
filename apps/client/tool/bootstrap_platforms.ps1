[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ClientRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Flutter = Get-Command flutter -ErrorAction SilentlyContinue

if ($null -eq $Flutter) {
  Write-Error 'Flutter SDK was not found. Install it separately, then rerun this script. This script never installs software.'
  exit 1
}

$TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("mywechat-flutter-platforms-{0}" -f [guid]::NewGuid().ToString('N'))
$PlatformNames = @('android', 'ios', 'web', 'windows', 'linux')

function Ensure-AndroidPermission {
  param(
    [Parameter(Mandatory = $true)][string]$ManifestPath,
    [Parameter(Mandatory = $true)][string]$Permission
  )

  [xml]$Document = Get-Content -LiteralPath $ManifestPath -Raw
  $Namespace = 'http://schemas.android.com/apk/res/android'
  $Root = $Document.DocumentElement
  foreach ($Node in @($Root.SelectNodes('uses-permission'))) {
    if ($Node.GetAttribute('name', $Namespace) -eq $Permission) {
      return
    }
  }

  $Element = $Document.CreateElement('uses-permission')
  $Attribute = $Document.CreateAttribute('android', 'name', $Namespace)
  $Attribute.Value = $Permission
  [void]$Element.Attributes.Append($Attribute)
  [void]$Root.PrependChild($Element)
  $Document.Save($ManifestPath)
}

function Get-NextElementNode {
  param([Parameter(Mandatory = $true)][System.Xml.XmlNode]$Node)

  $Current = $Node.NextSibling
  while ($null -ne $Current -and $Current.NodeType -ne [System.Xml.XmlNodeType]::Element) {
    $Current = $Current.NextSibling
  }
  return $Current
}

function Ensure-PlistString {
  param(
    [Parameter(Mandatory = $true)][string]$PlistPath,
    [Parameter(Mandatory = $true)][string]$Key,
    [Parameter(Mandatory = $true)][string]$Value
  )

  [xml]$Document = Get-Content -LiteralPath $PlistPath -Raw
  $Dictionary = $Document.plist.dict
  foreach ($Child in @($Dictionary.ChildNodes)) {
    if ($Child.Name -eq 'key' -and $Child.InnerText -eq $Key) {
      $ValueNode = Get-NextElementNode -Node $Child
      if ($null -eq $ValueNode -or $ValueNode.Name -ne 'string') {
        throw "Info.plist key $Key does not have a string value"
      }
      $ValueNode.InnerText = $Value
      $Document.Save($PlistPath)
      return
    }
  }

  $KeyNode = $Document.CreateElement('key')
  $KeyNode.InnerText = $Key
  [void]$Dictionary.AppendChild($KeyNode)
  $StringNode = $Document.CreateElement('string')
  $StringNode.InnerText = $Value
  [void]$Dictionary.AppendChild($StringNode)
  $Document.Save($PlistPath)
}

function Ensure-PlistArrayString {
  param(
    [Parameter(Mandatory = $true)][string]$PlistPath,
    [Parameter(Mandatory = $true)][string]$Key,
    [Parameter(Mandatory = $true)][string]$Value
  )

  [xml]$Document = Get-Content -LiteralPath $PlistPath -Raw
  $Dictionary = $Document.plist.dict
  $ArrayNode = $null
  foreach ($Child in @($Dictionary.ChildNodes)) {
    if ($Child.Name -eq 'key' -and $Child.InnerText -eq $Key) {
      $ArrayNode = Get-NextElementNode -Node $Child
      if ($null -eq $ArrayNode -or $ArrayNode.Name -ne 'array') {
        throw "Info.plist key $Key does not have an array value"
      }
      break
    }
  }

  if ($null -eq $ArrayNode) {
    $KeyNode = $Document.CreateElement('key')
    $KeyNode.InnerText = $Key
    [void]$Dictionary.AppendChild($KeyNode)
    $ArrayNode = $Document.CreateElement('array')
    [void]$Dictionary.AppendChild($ArrayNode)
  }

  $Existing = @($ArrayNode.ChildNodes) | Where-Object {
    $_.Name -eq 'string' -and $_.InnerText -eq $Value
  }
  if ($Existing.Count -eq 0) {
    $StringNode = $Document.CreateElement('string')
    $StringNode.InnerText = $Value
    [void]$ArrayNode.AppendChild($StringNode)
  }
  $Document.Save($PlistPath)
}

function Ensure-AndroidMinSdk {
  param([Parameter(Mandatory = $true)][string]$GradlePath)

  $Content = [System.IO.File]::ReadAllText($GradlePath)
  $Updated = [regex]::Replace(
    $Content,
    'minSdk\s*=\s*flutter\.minSdkVersion',
    'minSdk = 23'
  )
  if ($Updated -ne $Content) {
    [System.IO.File]::WriteAllText($GradlePath, $Updated)
  }
}

function Ensure-IosPlatform {
  param([Parameter(Mandatory = $true)][string]$PodfilePath)

  $Content = [System.IO.File]::ReadAllText($PodfilePath)
  $Pattern = '(?m)^\s*#?\s*platform\s+:ios,\s*[''"][^''"]+[''"]\s*$'
  $Updated = [regex]::Replace($Content, $Pattern, "platform :ios, '15.0'", 1)
  if ($Updated -eq $Content -and $Content -notmatch '(?m)^\s*platform\s+:ios') {
    $Updated = "platform :ios, '15.0'`n$Content"
  }
  [System.IO.File]::WriteAllText($PodfilePath, $Updated)
}

try {
  Write-Host 'Generating Flutter Android, iOS, Web, Windows, and Linux templates in a temporary directory...'
  # Quoted: an unquoted comma list is an array in PowerShell.
  & $Flutter.Source create '--platforms=android,ios,web,windows,linux' --project-name mywechat_client $TempRoot
  if ($LASTEXITCODE -ne 0) {
    throw "flutter create failed with exit code $LASTEXITCODE"
  }

  foreach ($Platform in $PlatformNames) {
    $Source = Join-Path $TempRoot $Platform
    $Destination = Join-Path $ClientRoot $Platform
    if (Test-Path -LiteralPath $Destination) {
      Write-Host "Skipping existing platform directory: $Platform (nothing overwritten)" -ForegroundColor Yellow
    }
    else {
      Copy-Item -LiteralPath $Source -Destination $Destination -Recurse
      Write-Host "Added platform directory: $Platform" -ForegroundColor Green
    }
  }

  $MetadataSource = Join-Path $TempRoot '.metadata'
  $MetadataDestination = Join-Path $ClientRoot '.metadata'
  if (-not (Test-Path -LiteralPath $MetadataDestination)) {
    Copy-Item -LiteralPath $MetadataSource -Destination $MetadataDestination
  }

  $Manifest = Join-Path $ClientRoot 'android\app\src\main\AndroidManifest.xml'
  if (Test-Path -LiteralPath $Manifest) {
    Ensure-AndroidPermission -ManifestPath $Manifest -Permission 'android.permission.INTERNET'
    Ensure-AndroidPermission -ManifestPath $Manifest -Permission 'android.permission.CAMERA'
    Ensure-AndroidPermission -ManifestPath $Manifest -Permission 'android.permission.RECORD_AUDIO'
    Ensure-AndroidPermission -ManifestPath $Manifest -Permission 'android.permission.POST_NOTIFICATIONS'
  }

  $AndroidGradle = Join-Path $ClientRoot 'android\app\build.gradle.kts'
  if (Test-Path -LiteralPath $AndroidGradle) {
    Ensure-AndroidMinSdk -GradlePath $AndroidGradle
  }

  $InfoPlist = Join-Path $ClientRoot 'ios\Runner\Info.plist'
  if (Test-Path -LiteralPath $InfoPlist) {
    Ensure-PlistString -PlistPath $InfoPlist -Key 'NSCameraUsageDescription' -Value 'Used for profile photos, scanning friend QR codes, and one-to-one video calls.'
    Ensure-PlistString -PlistPath $InfoPlist -Key 'NSMicrophoneUsageDescription' -Value 'Used for one-to-one audio and video calls.'
    Ensure-PlistArrayString -PlistPath $InfoPlist -Key 'UIBackgroundModes' -Value 'remote-notification'
  }

  $Podfile = Join-Path $ClientRoot 'ios\Podfile'
  if (Test-Path -LiteralPath $Podfile) {
    Ensure-IosPlatform -PodfilePath $Podfile
  }

  Write-Host ''
  Write-Host 'Platform initialization completed. Existing pubspec.yaml and lib/ were never copy targets.' -ForegroundColor Green
  Write-Host 'Android checked: INTERNET, CAMERA, RECORD_AUDIO, POST_NOTIFICATIONS, minSdk 23.'
  Write-Host 'iOS checked: camera/microphone descriptions, remote-notification background mode, iOS 15 target (Firebase requirement).'
  Write-Host 'You must still enable Push Notifications and Background Modes in Xcode with the real signing team.' -ForegroundColor Yellow
  Write-Host 'Run tool/configure_firebase_web.ps1 before a production Web build.' -ForegroundColor Yellow
  Write-Host 'Web camera, microphone, service workers, and push require localhost or HTTPS.' -ForegroundColor Yellow
}
finally {
  if (Test-Path -LiteralPath $TempRoot) {
    Remove-Item -LiteralPath $TempRoot -Recurse -Force
  }
}
