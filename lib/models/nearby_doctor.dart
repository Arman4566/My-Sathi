/// A single doctor/clinic returned by the "Find nearby doctors" backend
/// search (see backend/doctors.js — powered by SerpApi's Google Maps
/// engine). Never persisted locally — fetched fresh each time the patient
/// searches, same as chat/report results from ai_backend_service.dart.
class NearbyDoctor {
  final String placeId;
  // Google's internal id for the place; needed to load the details sheet
  // (full hours, website, reviews). Null if the search result lacked one.
  final String? dataId;
  final String name;
  final String specialty;
  // What Google Maps itself calls this place, e.g. "Cardiologist" or
  // "Multi-speciality clinic" — more specific than [specialty].
  final String placeType;
  final double rating;
  final int reviewCount;
  final String address;
  final bool? isOpenNow;
  // Google's own live status text, e.g. "Open ⋅ Closes 8 pm".
  final String? openState;
  final String? hoursToday;
  final double? latitude;
  final double? longitude;
  final double? distanceKm;
  final String? phone;
  final String? website;
  final String? thumbnail;
  final String? description;
  final String mapsUrl;
  final String? directionsUrl;

  NearbyDoctor({
    required this.placeId,
    this.dataId,
    required this.name,
    required this.specialty,
    this.placeType = '',
    required this.rating,
    required this.reviewCount,
    required this.address,
    this.isOpenNow,
    this.openState,
    this.hoursToday,
    this.latitude,
    this.longitude,
    this.distanceKm,
    this.phone,
    this.website,
    this.thumbnail,
    this.description,
    required this.mapsUrl,
    this.directionsUrl,
  });

  factory NearbyDoctor.fromJson(Map<String, dynamic> j) {
    return NearbyDoctor(
      placeId: j['placeId'] as String? ?? '',
      dataId: j['dataId'] as String?,
      name: j['name'] as String? ?? 'Unknown',
      specialty: j['specialty'] as String? ?? '',
      placeType: j['placeType'] as String? ?? '',
      rating: (j['rating'] as num?)?.toDouble() ?? 0,
      reviewCount: (j['reviewCount'] as num?)?.toInt() ?? 0,
      address: j['address'] as String? ?? '',
      isOpenNow: j['isOpenNow'] as bool?,
      openState: j['openState'] as String?,
      hoursToday: j['hoursToday'] as String?,
      latitude: (j['latitude'] as num?)?.toDouble(),
      longitude: (j['longitude'] as num?)?.toDouble(),
      distanceKm: (j['distanceKm'] as num?)?.toDouble(),
      phone: j['phone'] as String?,
      website: j['website'] as String?,
      thumbnail: j['thumbnail'] as String?,
      description: j['description'] as String?,
      mapsUrl: j['mapsUrl'] as String? ?? '',
      directionsUrl: j['directionsUrl'] as String?,
    );
  }

  bool get hasLocation => latitude != null && longitude != null;
}

/// How the backend should order results — see `comparators` in
/// backend/doctors.js. [apiValue] is what's sent over the wire.
enum DoctorSort {
  best('best'),
  distance('distance'),
  rating('rating'),
  reviews('reviews');

  final String apiValue;
  const DoctorSort(this.apiValue);
}

/// Result of the combined specialist-match + nearby-search call — see
/// DoctorFinderService.findNearbyDoctors.
class DoctorSearchResult {
  final String specialist;
  final String specialistReason;
  final double minRating;
  final int minReviews;
  final int page;
  final bool hasMore;
  final List<NearbyDoctor> doctors;

  DoctorSearchResult({
    required this.specialist,
    required this.specialistReason,
    required this.minRating,
    required this.minReviews,
    this.page = 0,
    this.hasMore = false,
    required this.doctors,
  });

  factory DoctorSearchResult.fromJson(Map<String, dynamic> j) {
    final list = (j['doctors'] as List?) ?? [];
    return DoctorSearchResult(
      specialist: j['specialist'] as String? ?? 'General Physician',
      specialistReason: j['specialistReason'] as String? ?? '',
      minRating: (j['minRating'] as num?)?.toDouble() ?? 4.0,
      minReviews: (j['minReviews'] as num?)?.toInt() ?? 5,
      page: (j['page'] as num?)?.toInt() ?? 0,
      hasMore: j['hasMore'] as bool? ?? false,
      doctors: list
          .map((e) => NearbyDoctor.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

/// One day's opening hours, e.g. day "monday", hours "9 am–8 pm".
class DoctorHoursEntry {
  final String day;
  final String hours;
  DoctorHoursEntry({required this.day, required this.hours});
}

class DoctorReview {
  final String author;
  final double? rating;
  final String date;
  final String text;
  DoctorReview({required this.author, this.rating, required this.date, required this.text});
}

/// Extra detail for one doctor, loaded only when the patient opens their
/// card (POST /api/doctors/details).
class DoctorDetails {
  final String? address;
  final String? phone;
  final String? website;
  final String? description;
  final String? openState;
  final List<DoctorHoursEntry> hours;
  final List<DoctorReview> reviews;

  DoctorDetails({
    this.address,
    this.phone,
    this.website,
    this.description,
    this.openState,
    this.hours = const [],
    this.reviews = const [],
  });

  factory DoctorDetails.fromJson(Map<String, dynamic> j) {
    return DoctorDetails(
      address: j['address'] as String?,
      phone: j['phone'] as String?,
      website: j['website'] as String?,
      description: j['description'] as String?,
      openState: j['openState'] as String?,
      hours: ((j['hours'] as List?) ?? [])
          .map((e) => DoctorHoursEntry(
                day: (e as Map<String, dynamic>)['day'] as String? ?? '',
                hours: e['hours'] as String? ?? '',
              ))
          .toList(),
      reviews: ((j['reviews'] as List?) ?? [])
          .map((e) => DoctorReview(
                author: (e as Map<String, dynamic>)['author'] as String? ?? '',
                rating: (e['rating'] as num?)?.toDouble(),
                date: e['date'] as String? ?? '',
                text: e['text'] as String? ?? '',
              ))
          .toList(),
    );
  }
}
