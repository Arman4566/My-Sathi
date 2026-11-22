/// A single doctor/clinic returned by the "Find nearby doctors" backend
/// search (see backend/doctors.js). Never persisted locally — this is
/// fetched fresh each time the patient searches, same as chat/report
/// results from ai_backend_service.dart.
class NearbyDoctor {
  final String placeId;
  final String name;
  final String specialty;
  final double rating;
  final int reviewCount;
  final String address;
  final bool? isOpenNow;
  final double? latitude;
  final double? longitude;
  final String? phone;
  final String mapsUrl;

  NearbyDoctor({
    required this.placeId,
    required this.name,
    required this.specialty,
    required this.rating,
    required this.reviewCount,
    required this.address,
    this.isOpenNow,
    this.latitude,
    this.longitude,
    this.phone,
    required this.mapsUrl,
  });

  factory NearbyDoctor.fromJson(Map<String, dynamic> j) {
    return NearbyDoctor(
      placeId: j['placeId'] as String? ?? '',
      name: j['name'] as String? ?? 'Unknown',
      specialty: j['specialty'] as String? ?? '',
      rating: (j['rating'] as num?)?.toDouble() ?? 0,
      reviewCount: (j['reviewCount'] as num?)?.toInt() ?? 0,
      address: j['address'] as String? ?? '',
      isOpenNow: j['isOpenNow'] as bool?,
      latitude: (j['latitude'] as num?)?.toDouble(),
      longitude: (j['longitude'] as num?)?.toDouble(),
      phone: j['phone'] as String?,
      mapsUrl: j['mapsUrl'] as String? ?? '',
    );
  }
}

/// Result of the combined specialist-match + nearby-search call — see
/// DoctorFinderService.findNearbyDoctors.
class DoctorSearchResult {
  final String specialist;
  final String specialistReason;
  final double minRating;
  final int minReviews;
  final List<NearbyDoctor> doctors;

  DoctorSearchResult({
    required this.specialist,
    required this.specialistReason,
    required this.minRating,
    required this.minReviews,
    required this.doctors,
  });

  factory DoctorSearchResult.fromJson(Map<String, dynamic> j) {
    final list = (j['doctors'] as List?) ?? [];
    return DoctorSearchResult(
      specialist: j['specialist'] as String? ?? 'General Physician',
      specialistReason: j['specialistReason'] as String? ?? '',
      minRating: (j['minRating'] as num?)?.toDouble() ?? 4.0,
      minReviews: (j['minReviews'] as num?)?.toInt() ?? 5,
      doctors: list
          .map((e) => NearbyDoctor.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}
