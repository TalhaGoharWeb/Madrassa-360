/// Master Admin "Functions" health tile — pure probe-result mapping.
///
/// The dashboard probes the `provision-tenant` Edge Function with a
/// deliberately invalid payload (`{'__health_probe': true}`) because there
/// is no safe no-op endpoint. The mapping below is the single place that
/// decides what a probe outcome means, kept pure (no client, no logging)
/// so unit tests can pin it without Supabase.
///
/// The honest reading of a probe outcome:
/// * Any HTTP status except 404 proves the function is deployed and
///   answering. A 2xx success does — and so does a 4xx/5xx rejection:
///   the probe payload is invalid by design, so the function rejecting
///   it IS the proof of reachability. That is a warning ("reachable,
///   unverified"), never a faked green.
/// * 404 means the function is not deployed.
/// * No HTTP response at all (network failure, timeout, relay error)
///   proves nothing — unknown, and the caller renders the underlying
///   error instead (the returned detail is null in that case).

import 'widgets/ma_widgets.dart';

/// Maps a provision-tenant health-probe outcome to the Functions tile.
///
/// [httpStatus] is the HTTP status the probe received, or null when no
/// response arrived at all. A status of 0 (the `FunctionsFetchException`
/// convention for "no response") is treated the same as null.
///
/// Returns the tile status plus the detail line, or a null detail when
/// the caller must render the underlying error (the no-response case).
({MaHealth status, String? detail}) mapProvisionTenantProbe({
  required int? httpStatus,
}) {
  if (httpStatus == null || httpStatus == 0) {
    return (status: MaHealth.unknown, detail: null);
  }
  if (httpStatus == 404) {
    return (
      status: MaHealth.unknown,
      detail: 'provision-tenant not deployed (404)',
    );
  }
  return (
    status: MaHealth.warning,
    detail: 'provision-tenant responded (HTTP $httpStatus); probe payload '
        'rejected or accepted upstream — treat as "reachable, unverified".',
  );
}
