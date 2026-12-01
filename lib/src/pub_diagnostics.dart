import 'process_runner.dart';
import 'report.dart';

Resolution classifyPubFailure(
  CommandResult result,
  ResolutionMode mode,
  List<String> privatePaths,
) {
  Resolution classified(Outcome outcome, String diagnostic) => Resolution(
    outcome,
    diagnostic: diagnostic,
    elapsedMilliseconds: result.elapsedMilliseconds,
  );
  if (result.timedOut) {
    return classified(
      Outcome.timeout,
      'Pub did not finish before the timeout.',
    );
  }
  if (result.truncated) {
    return classified(
      Outcome.toolFailure,
      'Pub output exceeded the capture limit. Re-run Pub to inspect the failure.',
    );
  }

  final output = sanitizeDiagnostic(
    '${result.stdout}\n${result.stderr}',
    privatePaths,
  );
  if (_infrastructureFailure.hasMatch(output)) {
    return classified(
      Outcome.toolFailure,
      'Pub reported a dependency source, network, cache or host error.',
    );
  }
  if (mode == ResolutionMode.locked) {
    for (final line in output.split('\n')) {
      if (_isLockfileFailure(line)) {
        return classified(
          Outcome.lockfileRejected,
          _boundedDiagnostic(line.trim()),
        );
      }
    }
  }
  final paragraphs = output.split(_paragraphBreak);
  for (final paragraph in paragraphs.reversed) {
    if (_solverFailure.hasMatch(paragraph)) {
      return classified(Outcome.conflict, _boundedDiagnostic(paragraph.trim()));
    }
  }
  return classified(
    Outcome.toolFailure,
    'Flutter exited without a recognized solver diagnostic. '
    'Re-run the displayed Flutter command to inspect its output.',
  );
}

final _solverFailure = RegExp(
  r'\bversion solving failed\.',
  caseSensitive: false,
);
final _paragraphBreak = RegExp(r'\n[ \t]*\n');
final _staleLockfile = RegExp(r'out of date|is not up.to.date');

bool _isLockfileFailure(String line) {
  final text = line.trimLeft().toLowerCase();
  final namesLockfile =
      text.contains(pubLockfileName) || text.contains('lockfile');
  return namesLockfile &&
      ((text.startsWith('unable to satisfy ') &&
              text.contains(pubLockfileName)) ||
          _staleLockfile.hasMatch(text));
}

final _infrastructureFailure = RegExp(
  r'\b(?:SocketException|HandshakeException|Could not resolve host|'
  r'Socket error|Got TLS error|Failed host lookup|'
  r'authorization failed|connection (?:refused|reset)|'
  r'could not find package .* in cache|failed to fetch)\b|'
  r'\b(?:401|403|429|5\d\d) (?:Unauthorized|Forbidden|Too Many Requests|'
  r'(?:Internal Server |Service )?Error|Service Unavailable)\b',
  caseSensitive: false,
);

final _ansiSequence = RegExp(r'\x1b\[[0-?]*[ -/]*[@-~]');
final _unsafeCharacters = RegExp(
  r'[\x00-\x08\x0b-\x1f\x7f\u202a-\u202e\u2066-\u2069]',
);
final _url = RegExp(r"https?://[^\s'\x22<>]+", caseSensitive: false);

String sanitizeDiagnostic(String value, List<String> privatePaths) {
  var clean = value
      .replaceAll(_ansiSequence, '')
      .replaceAll('\r\n', '\n')
      .replaceAll(_unsafeCharacters, '')
      .replaceAll(_url, '<URL redacted>');
  for (final path in privatePaths.where((path) => path.length > 1)) {
    clean = clean.replaceAll(path, '<local path>');
  }
  return clean;
}

String _boundedDiagnostic(String text) {
  const limit = 2000;
  if (text.length <= limit) return text;
  var start = text.length - limit;
  final first = text.codeUnitAt(start);
  // A low surrogate at the cutoff is the second half of a character.
  if (first >= 0xdc00 && first <= 0xdfff) start++;
  return '… ${text.substring(start)}';
}
