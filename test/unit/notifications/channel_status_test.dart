// Sweep W2 #14: send-notification channel status classification.
// Only config states skip (never retried); *_failed/*_error and
// unknown statuses fail so the outbox retries with backoff.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/notifications/notification_models.dart';

void main() {
  group('classifyChannelStatus', () {
    test('config states skip', () {
      for (final status in [
        'email_unconfigured',
        'no_recipients',
        'no_fcm_configured',
      ]) {
        final r = classifyChannelStatus('email', status);
        expect(r.isSkipped, isTrue, reason: status);
      }
    });

    test('failures and errors retry (failed, not skipped)', () {
      for (final status in [
        'fcm_send_failed',
        'fcm_error',
        'email_send_failed',
        'email_error',
        'oauth_token_failed',
      ]) {
        final r = classifyChannelStatus('push', status);
        expect(r.isFailed, isTrue, reason: status);
        expect(r.reason, 'push_$status');
      }
    });

    test('unknown status fails rather than silently dropping', () {
      expect(classifyChannelStatus('email', 'unknown').isFailed, isTrue);
      expect(classifyChannelStatus('push', '').isFailed, isTrue);
    });
  });
}
