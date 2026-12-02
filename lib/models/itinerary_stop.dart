class ItineraryValidationException implements Exception {
  const ItineraryValidationException(this.message);

  final String message;

  @override
  String toString() => message;
}

class ItineraryStop {
  const ItineraryStop({
    required this.id,
    required this.activityId,
    required this.title,
    required this.date,
    required this.startMinute,
    required this.durationMinutes,
    required this.costCents,
    required this.revision,
  });

  final String id;
  final String activityId;
  final String title;

  // Calendar date and minutes after midnight in the trip's time zone.
  final String date;
  final int startMinute;
  final int durationMinutes;

  final int costCents;
  final int revision;

  int get endMinute => startMinute + durationMinutes;

  String get startLabel => _formatMinute(startMinute);

  String get endLabel => _formatMinute(endMinute);

  factory ItineraryStop.fromMap(
    String id,
    Map<String, dynamic> data,
  ) {
    final activityId = data['activityId'];
    final title = data['title'];
    final date = data['date'];
    final startMinute = data['startMinute'];
    final durationMinutes = data['durationMinutes'];
    final costCents = data['costCents'];
    final revision = data['revision'];

    if (activityId is! String ||
        title is! String ||
        date is! String ||
        startMinute is! int ||
        durationMinutes is! int ||
        costCents is! int ||
        revision is! int) {
      throw const ItineraryValidationException(
        'This itinerary stop contains invalid data.',
      );
    }

    final stop = ItineraryStop(
      id: id,
      activityId: activityId,
      title: title,
      date: date,
      startMinute: startMinute,
      durationMinutes: durationMinutes,
      costCents: costCents,
      revision: revision,
    );

    stop.validate();

    return stop;
  }

  Map<String, dynamic> toMap() {
    validate();

    return {
      'activityId': activityId,
      'title': title,
      'date': date,
      'startMinute': startMinute,
      'durationMinutes': durationMinutes,
      'costCents': costCents,
      'revision': revision,
    };
  }

  void validate({
    String? tripStartDate,
    String? tripEndDate,
  }) {
    if (id.trim().isEmpty || activityId.trim().isEmpty) {
      throw const ItineraryValidationException(
        'An itinerary stop must identify its activity.',
      );
    }

    if (title.trim().isEmpty || title.length > 120) {
      throw const ItineraryValidationException(
        'Activity titles must contain 1–120 characters.',
      );
    }

    if (!_isCalendarDate(date)) {
      throw const ItineraryValidationException(
        'Enter a valid activity date using YYYY-MM-DD.',
      );
    }

    if (tripStartDate != null && !_isCalendarDate(tripStartDate)) {
      throw const ItineraryValidationException(
        'The trip start date is invalid.',
      );
    }

    if (tripEndDate != null && !_isCalendarDate(tripEndDate)) {
      throw const ItineraryValidationException(
        'The trip end date is invalid.',
      );
    }

    if (tripStartDate != null &&
        tripEndDate != null &&
        tripStartDate.compareTo(tripEndDate) > 0) {
      throw const ItineraryValidationException(
        'The trip end date must not precede its start date.',
      );
    }

    if ((tripStartDate != null && date.compareTo(tripStartDate) < 0) ||
        (tripEndDate != null && date.compareTo(tripEndDate) > 0)) {
      throw const ItineraryValidationException(
        'Choose an activity date within the trip dates.',
      );
    }

    if (startMinute < 0 || startMinute >= 1440) {
      throw const ItineraryValidationException(
        'Choose a start time between 00:00 and 23:59.',
      );
    }

    if (durationMinutes < 1 || endMinute > 1440) {
      throw const ItineraryValidationException(
        'The activity must last at least one minute and finish by midnight.',
      );
    }

    if (costCents < 0 || costCents > 9007199254740991) {
      throw const ItineraryValidationException(
        'Enter a valid nonnegative activity cost.',
      );
    }

    if (revision < 1) {
      throw const ItineraryValidationException(
        'The itinerary stop revision is invalid.',
      );
    }
  }

  bool overlaps(ItineraryStop other) {
    validate();
    other.validate();

    return date == other.date &&
        startMinute < other.endMinute &&
        other.startMinute < endMinute;
  }

  static bool _isCalendarDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) {
      return false;
    }

    final year = int.parse(value.substring(0, 4));
    final month = int.parse(value.substring(5, 7));
    final day = int.parse(value.substring(8, 10));

    if (year < 1) {
      return false;
    }

    final parsed = DateTime.utc(year, month, day);

    return parsed.year == year &&
        parsed.month == month &&
        parsed.day == day;
  }

  static String _formatMinute(int minute) {
    final hours = (minute ~/ 60).toString().padLeft(2, '0');
    final minutes = (minute % 60).toString().padLeft(2, '0');

    return '$hours:$minutes';
  }
}