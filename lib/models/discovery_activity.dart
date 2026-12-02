class ActivityDataException implements Exception {
  const ActivityDataException(this.message);

  final String message;

  @override
  String toString() => message;
}

class DiscoveryActivity {
  const DiscoveryActivity({
    required this.id,
    required this.title,
    required this.description,
    required this.destinationId,
    required this.category,
    required this.latitude,
    required this.longitude,
    required this.estimatedCostCents,
    required this.durationMinutes,
    required this.stepFree,
    required this.available,
    required this.verifiedAt,
    required this.sourceUrl,
  });

  static const categories = [
    'Food',
    'Culture',
    'Nature',
    'Shopping',
    'Entertainment',
  ];

  static const freshnessWindow = Duration(days: 30);

  final String id;
  final String title;
  final String description;
  final String destinationId;
  final String category;
  final double latitude;
  final double longitude;
  final int estimatedCostCents;
  final int durationMinutes;

  // Null means accessibility has not been confirmed.
  final bool? stepFree;

  final bool available;
  final DateTime verifiedAt;
  final String sourceUrl;

  factory DiscoveryActivity.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final title = data['title'];
    final description = data['description'];
    final destinationId = data['destinationId'];
    final category = data['category'];
    final latitude = data['latitude'];
    final longitude = data['longitude'];
    final cost = data['estimatedCostCents'];
    final duration = data['durationMinutes'];
    final stepFree = data['stepFree'];
    final available = data['available'];
    final verifiedAt = data['verifiedAt'];
    final sourceUrl = data['sourceUrl'];

    if (title is! String ||
        description is! String ||
        destinationId is! String ||
        category is! String ||
        latitude is! num ||
        longitude is! num ||
        cost is! int ||
        duration is! int ||
        (stepFree != null && stepFree is! bool) ||
        available is! bool ||
        verifiedAt is! DateTime ||
        sourceUrl is! String) {
      throw const ActivityDataException(
        'An activity contains missing or invalid information.',
      );
    }

    final activity = DiscoveryActivity(
      id: id,
      title: title,
      description: description,
      destinationId: destinationId,
      category: category,
      latitude: latitude.toDouble(),
      longitude: longitude.toDouble(),
      estimatedCostCents: cost,
      durationMinutes: duration,
      stepFree: stepFree as bool?,
      available: available,
      verifiedAt: verifiedAt.toUtc(),
      sourceUrl: sourceUrl,
    );

    activity.validate();

    return activity;
  }

  void validate() {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id)) {
      throw const ActivityDataException(
        'The activity identifier is invalid.',
      );
    }

    if (title.trim().isEmpty || title.length > 120) {
      throw const ActivityDataException(
        'The activity title is invalid.',
      );
    }

    if (description.trim().isEmpty || description.length > 2000) {
      throw const ActivityDataException(
        'The activity description is invalid.',
      );
    }

    if (destinationId != 'atlanta' || !categories.contains(category)) {
      throw const ActivityDataException(
        'The activity destination or category is unsupported.',
      );
    }

    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        longitude < -180 ||
        longitude > 180) {
      throw const ActivityDataException(
        'The activity location is invalid.',
      );
    }

    if (estimatedCostCents < 0 ||
        estimatedCostCents > 9007199254740991) {
      throw const ActivityDataException(
        'The estimated activity cost is invalid.',
      );
    }

    if (durationMinutes < 1 || durationMinutes > 1440) {
      throw const ActivityDataException(
        'The estimated activity duration is invalid.',
      );
    }

    final source = Uri.tryParse(sourceUrl);

    if (source == null ||
        source.scheme != 'https' ||
        source.host.isEmpty ||
        source.userInfo.isNotEmpty) {
      throw const ActivityDataException(
        'The activity must include a valid HTTPS source.',
      );
    }
  }

  bool isFreshAt(DateTime now) {
    final age = now.toUtc().difference(verifiedAt.toUtc());

    return !age.isNegative && age < freshnessWindow;
  }

  bool matches({
    required String destination,
    String? selectedCategory,
    int? maximumCostCents,
    bool requiresStepFree = false,
  }) {
    return destinationId == destination &&
        available &&
        (selectedCategory == null || category == selectedCategory) &&
        (maximumCostCents == null ||
            estimatedCostCents <= maximumCostCents) &&
        (!requiresStepFree || stepFree == true);
  }
}