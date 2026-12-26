import 'package:flutter/foundation.dart';

class StoreRenewIntent {
  const StoreRenewIntent({required this.planId, required this.subscriptionId});

  final int planId;
  final int subscriptionId;
}

/// A one-shot request from the dashboard renewal button: navigate to the store
/// and open the current plan's renewal sheet for this subscription.
final ValueNotifier<StoreRenewIntent?> storeRenewIntent =
    ValueNotifier<StoreRenewIntent?>(null);
