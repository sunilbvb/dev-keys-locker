import 'dart:async';
import 'dart:io';

/// Native OS biometric / user-presence confirmation gate (Touch ID on macOS,
/// Windows Hello on Windows) for sensitive operations such as `prod` secrets.
abstract class BiometricGate {
  Future<bool> authenticate(String reason);
}

/// Always approves (used in unit tests or when auth gating is disabled).
class AllowAllBiometricGate implements BiometricGate {
  const AllowAllBiometricGate();

  @override
  Future<bool> authenticate(String reason) async => true;
}

/// Prompts the user via macOS `LocalAuthentication` (Touch ID / Apple Watch /
/// login password) using `/usr/bin/swift`.
class MacOsBiometricGate implements BiometricGate {
  const MacOsBiometricGate();

  @override
  Future<bool> authenticate(String reason) async {
    final safeReason = reason.replaceAll('"', r'\"');
    final script = '''
import Foundation
import LocalAuthentication

let ctx = LAContext()
var authError: NSError?
let policy = LAPolicy.deviceOwnerAuthentication
let sem = DispatchSemaphore(value: 0)
var ok = false

if ctx.canEvaluatePolicy(policy, error: &authError) {
  ctx.evaluatePolicy(policy, localizedReason: "$safeReason") { success, _ in
    ok = success
    sem.signal()
  }
  _ = sem.wait(timeout: .now() + 60)
}
exit(ok ? 0 : 1)
''';
    final process = await Process.start('/usr/bin/swift', ['-']);
    process.stdin.write(script);
    await process.stdin.close();
    final code = await process.exitCode;
    return code == 0;
  }
}

/// Prompts the user via Windows Hello (`UserConsentVerifier`) through PowerShell.
class WindowsBiometricGate implements BiometricGate {
  const WindowsBiometricGate();

  @override
  Future<bool> authenticate(String reason) async {
    final safeReason = reason.replaceAll("'", "''");
    final psScript = '''
Add-Type -AssemblyName System.Runtime.WindowsRuntime
\$null = [Windows.Security.Credentials.UI.UserConsentVerifier, Windows.Security.Credentials.UI, ContentType=WindowsRuntime]
\$asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object { \$_.Name -eq 'AsTask' -and \$_.GetParameters().Count -eq 1 -and \$_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]
\$op = [Windows.Security.Credentials.UI.UserConsentVerifier]::RequestVerificationAsync('$safeReason')
\$task = \$asTask.MakeGenericMethod([Windows.Security.Credentials.UI.UserConsentVerificationResult]).Invoke(\$null, @(\$op))
\$task.Wait()
if (\$task.Result -eq [Windows.Security.Credentials.UI.UserConsentVerificationResult]::Verified) { exit 0 } else { exit 1 }
''';
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      psScript,
    ]);
    return result.exitCode == 0;
  }
}

BiometricGate createPlatformBiometricGate() {
  if (Platform.isMacOS) return const MacOsBiometricGate();
  if (Platform.isWindows) return const WindowsBiometricGate();
  return const AllowAllBiometricGate();
}
