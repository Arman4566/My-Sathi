import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/nearby_doctor.dart';
import '../services/doctor_finder_service.dart';
import '../services/error_text.dart';
import '../services/settings_service.dart';
import '../services/app_text.dart';

/// Quick-pick specialties shown as chips so a patient who already knows
/// what they need can skip typing a symptom (and skip the AI matching
/// call on the backend entirely). Kept in sync with the fixed list in
/// backend/doctors.js — the backend falls back to "General Physician" for
/// anything it doesn't recognize, so these must be spelled identically.
const List<String> _quickSpecialties = [
  'General Physician',
  'Dentist',
  'Pediatrician',
  'Gynecologist',
  'Dermatologist',
  'Cardiologist',
  'ENT Specialist',
  'Orthopedist',
  'Ophthalmologist',
  'Psychiatrist',
];

class FindDoctorsScreen extends StatefulWidget {
  const FindDoctorsScreen({super.key});
  @override
  State<FindDoctorsScreen> createState() => _FindDoctorsScreenState();
}

class _FindDoctorsScreenState extends State<FindDoctorsScreen> {
  final _conditionController = TextEditingController();
  String? _selectedSpecialty;
  bool _searching = false;
  bool _loadingMore = false;
  String? _errorMessage;
  DoctorSearchResult? _result;
  // Doctors from every page loaded so far ("Load more" appends here).
  List<NearbyDoctor> _doctors = [];
  int _page = 0;
  bool _hasMore = false;
  double _radiusMeters = 5000;

  // Filters / sorting — changing one re-runs the search against the
  // backend (which serves repeats from its cache, so it costs nothing).
  DoctorSort _sort = DoctorSort.best;
  bool _openNow = false;
  bool _hasPhone = false;
  bool _topRated = false; // 4.5+ stars

  // Map view.
  bool _showMap = false;
  NearbyDoctor? _mapSelected;

  // The position and AI-resolved specialist from the first search of this
  // session. Refinements (filters, sort, load more, wider radius) reuse
  // them, so they don't re-ask for GPS and — importantly — don't call the
  // AI specialist-matching step again for the same symptom text.
  double? _lat;
  double? _lng;
  String? _resolvedSpecialist;
  String _specialistReason = '';

  @override
  void dispose() {
    _conditionController.dispose();
    super.dispose();
  }

  /// A brand-new search: re-reads GPS and re-interprets the typed symptom.
  Future<void> _search({double? radiusOverride}) => _runSearch(
        fresh: true,
        radiusOverride: radiusOverride,
      );

  /// Re-run with the current filters, keeping the location and specialist
  /// from the last search.
  Future<void> _refine({double? radiusOverride}) => _runSearch(
        fresh: _lat == null,
        radiusOverride: radiusOverride,
      );

  Future<void> _runSearch({
    required bool fresh,
    double? radiusOverride,
    bool loadMore = false,
  }) async {
    FocusScope.of(context).unfocus();
    setState(() {
      if (loadMore) {
        _loadingMore = true;
      } else {
        _searching = true;
      }
      _errorMessage = null;
    });

    try {
      if (fresh) {
        final position = await DoctorFinderService.instance.getCurrentLocation();
        _lat = position.latitude;
        _lng = position.longitude;
        _resolvedSpecialist = null;
      }
      final radius = radiusOverride ?? _radiusMeters;
      final nextPage = loadMore ? _page + 1 : 0;

      final specialty = _resolvedSpecialist ?? _selectedSpecialty;
      final result = await DoctorFinderService.instance.findNearbyDoctors(
        latitude: _lat!,
        longitude: _lng!,
        specialty: specialty,
        medicalCondition: specialty == null ? _conditionController.text : null,
        radiusMeters: radius,
        sort: _sort,
        openNow: _openNow,
        minRating: _topRated ? 4.5 : null,
        hasPhone: _hasPhone,
        page: nextPage,
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        if (fresh) _specialistReason = result.specialistReason;
        _resolvedSpecialist = result.specialist;
        _radiusMeters = radius;
        _page = result.page;
        _hasMore = result.hasMore;
        if (loadMore) {
          final seen = _doctors.map((d) => d.placeId).toSet();
          _doctors = [..._doctors, ...result.doctors.where((d) => !seen.contains(d.placeId))];
        } else {
          _doctors = result.doctors;
          _mapSelected = null;
        }
        _searching = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = friendlyError(e);
        _searching = false;
        _loadingMore = false;
      });
    }
  }

  Future<void> _widenSearch() async {
    await _refine(radiusOverride: (_radiusMeters * 2).clamp(500, 50000));
  }

  Future<void> _loadMore() => _runSearch(fresh: false, loadMore: true);

  void _openDetails(NearbyDoctor d) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _DoctorDetailsSheet(doctor: d),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.watch<SettingsService>().languageCode;
    return Scaffold(
      appBar: AppBar(title: Text(AppText.t('find_doctors', lang))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 40),
          children: [
            Text(
              AppText.t('find_doctors_desc', lang),
              style: TextStyle(color: Theme.of(context).hintColor),
            ),
            const SizedBox(height: 18),
            Text(AppText.t('describe_symptom_label', lang),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            TextField(
              controller: _conditionController,
              maxLines: 2,
              enabled: _selectedSpecialty == null,
              decoration: InputDecoration(
                hintText: AppText.t('describe_symptom_hint', lang),
                border: const OutlineInputBorder(),
              ),
              onChanged: (_) {
                if (_selectedSpecialty != null) {
                  setState(() => _selectedSpecialty = null);
                }
              },
            ),
            const SizedBox(height: 16),
            Text(AppText.t('or_pick_specialty', lang),
                style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: _quickSpecialties.map((s) {
                final selected = _selectedSpecialty == s;
                return ChoiceChip(
                  label: Text(s),
                  selected: selected,
                  onSelected: (sel) {
                    setState(() {
                      _selectedSpecialty = sel ? s : null;
                      if (sel) _conditionController.clear();
                    });
                  },
                );
              }).toList(),
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _searching ? null : () => _search(),
                icon: _searching
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.search),
                label: Text(_searching
                    ? AppText.t('finding_doctors', lang)
                    : AppText.t('search_nearby_doctors', lang)),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.info_outline, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      AppText.t('find_doctors_disclaimer', lang),
                      style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            if (_errorMessage != null) _errorCard(lang),
            if (_result != null) ..._resultSection(lang),
          ],
        ),
      ),
    );
  }

  Widget _errorCard(String lang) {
    return Card(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Icon(Icons.error_outline, color: Theme.of(context).colorScheme.onErrorContainer),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _errorMessage!,
                style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _resultSection(String lang) {
    final result = _result!;
    final widgets = <Widget>[
      Text(
        AppText.t('showing_specialist', lang).replaceFirst('{specialist}', result.specialist),
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      if (_specialistReason.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(_specialistReason, style: TextStyle(color: Theme.of(context).hintColor)),
      ],
      const SizedBox(height: 4),
      Text(
        AppText
            .t('good_review_filter_note', lang)
            .replaceFirst('{rating}', result.minRating.toStringAsFixed(1))
            .replaceFirst('{count}', result.minReviews.toString()),
        style: TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
      ),
      const SizedBox(height: 12),
      _filterBar(lang),
      const SizedBox(height: 12),
    ];

    if (_doctors.isEmpty) {
      widgets.add(Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            children: [
              Icon(Icons.search_off, color: Theme.of(context).hintColor, size: 32),
              const SizedBox(height: 8),
              Text(AppText.t('no_doctors_found', lang), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _searching ? null : _widenSearch,
                child: Text(AppText.t('widen_search', lang)),
              ),
            ],
          ),
        ),
      ));
      return widgets;
    }

    if (_showMap) {
      widgets.add(_mapView(lang));
    } else {
      widgets.addAll(_doctors.map((d) => _doctorCard(d, lang)));
    }

    widgets.add(const SizedBox(height: 8));
    if (_hasMore) {
      widgets.add(Center(
        child: OutlinedButton.icon(
          onPressed: (_searching || _loadingMore) ? null : _loadMore,
          icon: _loadingMore
              ? const SizedBox(
                  width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.expand_more),
          label: Text(AppText.t('load_more', lang)),
        ),
      ));
    }
    widgets.add(Center(
      child: TextButton(
        onPressed: _searching ? null : _widenSearch,
        child: Text(AppText.t('widen_search', lang)),
      ),
    ));
    return widgets;
  }

  /// Sort selector, quick filters, and the List/Map switch.
  Widget _filterBar(String lang) {
    String sortLabel(DoctorSort s) => switch (s) {
          DoctorSort.best => AppText.t('sort_best', lang),
          DoctorSort.distance => AppText.t('sort_nearest', lang),
          DoctorSort.rating => AppText.t('sort_top_rated', lang),
          DoctorSort.reviews => AppText.t('sort_most_reviewed', lang),
        };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('${AppText.t('sort_by', lang)}: ',
                style: const TextStyle(fontWeight: FontWeight.w600)),
            Expanded(
              child: DropdownButton<DoctorSort>(
                value: _sort,
                isExpanded: true,
                underline: const SizedBox.shrink(),
                items: DoctorSort.values
                    .map((s) => DropdownMenuItem(value: s, child: Text(sortLabel(s))))
                    .toList(),
                onChanged: _searching
                    ? null
                    : (v) {
                        if (v == null || v == _sort) return;
                        setState(() => _sort = v);
                        _refine();
                      },
              ),
            ),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                    value: false,
                    icon: const Icon(Icons.view_list_outlined, size: 18),
                    tooltip: AppText.t('view_list', lang)),
                ButtonSegment(
                    value: true,
                    icon: const Icon(Icons.map_outlined, size: 18),
                    tooltip: AppText.t('view_map', lang)),
              ],
              selected: {_showMap},
              onSelectionChanged: (v) => setState(() => _showMap = v.first),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            FilterChip(
              label: Text(AppText.t('filter_open_now', lang)),
              selected: _openNow,
              onSelected: _searching
                  ? null
                  : (v) {
                      setState(() => _openNow = v);
                      _refine();
                    },
            ),
            FilterChip(
              label: Text(AppText.t('filter_has_phone', lang)),
              selected: _hasPhone,
              onSelected: _searching
                  ? null
                  : (v) {
                      setState(() => _hasPhone = v);
                      _refine();
                    },
            ),
            FilterChip(
              label: Text(AppText.t('filter_top_rated', lang)),
              selected: _topRated,
              onSelected: _searching
                  ? null
                  : (v) {
                      setState(() => _topRated = v);
                      _refine();
                    },
            ),
          ],
        ),
        if (_searching)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(),
          ),
      ],
    );
  }

  /// OpenStreetMap-tiled map with a marker per doctor (SerpApi supplies
  /// the places and coordinates; it doesn't serve map tiles). Tapping a
  /// marker shows that doctor's card under the map.
  Widget _mapView(String lang) {
    final located = _doctors.where((d) => d.hasLocation).toList();
    final points = <LatLng>[
      if (_lat != null && _lng != null) LatLng(_lat!, _lng!),
      ...located.map((d) => LatLng(d.latitude!, d.longitude!)),
    ];
    if (located.isEmpty) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Text(AppText.t('map_no_locations', lang), textAlign: TextAlign.center),
        ),
      );
    }

    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            height: 340,
            child: FlutterMap(
              // New key per result set so the camera re-fits the markers.
              key: ValueKey('map-${_doctors.length}-${_sort.apiValue}-$_openNow-$_hasPhone-$_topRated'),
              options: MapOptions(
                initialCameraFit: CameraFit.coordinates(
                  coordinates: points,
                  padding: const EdgeInsets.all(48),
                  maxZoom: 16,
                ),
              ),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'patient_care_app',
                ),
                MarkerLayer(
                  markers: [
                    if (_lat != null && _lng != null)
                      Marker(
                        point: LatLng(_lat!, _lng!),
                        width: 28,
                        height: 28,
                        child: const Icon(Icons.my_location, color: Colors.blue, size: 26),
                      ),
                    ...located.map((d) {
                      final selected = _mapSelected?.placeId == d.placeId;
                      return Marker(
                        point: LatLng(d.latitude!, d.longitude!),
                        width: 44,
                        height: 44,
                        alignment: Alignment.topCenter,
                        child: GestureDetector(
                          onTap: () => setState(() => _mapSelected = d),
                          child: Icon(
                            Icons.location_on,
                            size: selected ? 44 : 36,
                            color: selected ? scheme.primary : Colors.redAccent,
                          ),
                        ),
                      );
                    }),
                  ],
                ),
                RichAttributionWidget(
                  attributions: [
                    TextSourceAttribution(
                      '© OpenStreetMap contributors',
                      onTap: () => launchUrl(
                        Uri.parse('https://www.openstreetmap.org/copyright'),
                        mode: LaunchMode.externalApplication,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_mapSelected != null)
          _doctorCard(_mapSelected!, lang)
        else
          Text(AppText.t('map_tap_marker', lang),
              style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13)),
      ],
    );
  }

  Widget _doctorCard(NearbyDoctor d, String lang) {
    final hasPhone = d.phone != null && d.phone!.isNotEmpty;
    final statusText = (d.openState != null && d.openState!.isNotEmpty)
        ? d.openState!
        : (d.isOpenNow == null
            ? null
            : (d.isOpenNow! ? AppText.t('open_now', lang) : AppText.t('closed_now', lang)));
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openDetails(d),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (d.thumbnail != null && d.thumbnail!.isNotEmpty) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Image.network(
                        d.thumbnail!,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const SizedBox(width: 56, height: 56),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(d.name,
                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                        const SizedBox(height: 2),
                        Text(d.placeType.isNotEmpty ? d.placeType : d.specialty,
                            style: TextStyle(
                                color: Theme.of(context).colorScheme.primary, fontSize: 13)),
                      ],
                    ),
                  ),
                  if (d.distanceKm != null)
                    Container(
                      margin: const EdgeInsets.only(left: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        AppText.t('distance_km', lang)
                            .replaceFirst('{km}', d.distanceKm!.toStringAsFixed(1)),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(context).colorScheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.star_rounded, size: 18, color: Colors.amber),
                  const SizedBox(width: 4),
                  Text(d.rating.toStringAsFixed(1),
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      AppText.t('reviews_count', lang)
                          .replaceFirst('{count}', d.reviewCount.toString()),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13),
                    ),
                  ),
                ],
              ),
              if (statusText != null) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Icon(Icons.access_time,
                        size: 16,
                        color: d.isOpenNow == true ? Colors.green.shade700 : Colors.grey),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        statusText,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: d.isOpenNow == true
                              ? Colors.green.shade800
                              : Theme.of(context).hintColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (d.address.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.location_on_outlined,
                        size: 16, color: Theme.of(context).hintColor),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(d.address,
                          style: TextStyle(color: Theme.of(context).hintColor, fontSize: 13)),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => DoctorFinderService.instance.openDirections(d),
                      icon: const Icon(Icons.directions_outlined, size: 18),
                      label: Text(AppText.t('directions', lang)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: hasPhone ? () => DoctorFinderService.instance.call(d) : null,
                      icon: const Icon(Icons.call_outlined, size: 18),
                      label: Text(AppText.t('call', lang)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Bottom sheet opened by tapping a doctor card: weekly opening hours,
/// website, description and a few top Google reviews. Loaded on demand
/// (POST /api/doctors/details) so SerpApi searches are only spent on
/// doctors the patient actually looks at.
class _DoctorDetailsSheet extends StatefulWidget {
  final NearbyDoctor doctor;
  const _DoctorDetailsSheet({required this.doctor});

  @override
  State<_DoctorDetailsSheet> createState() => _DoctorDetailsSheetState();
}

class _DoctorDetailsSheetState extends State<_DoctorDetailsSheet> {
  DoctorDetails? _details;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final details = await DoctorFinderService.instance.getDetails(widget.doctor);
      if (!mounted) return;
      setState(() {
        _details = details;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = friendlyError(e);
        _loading = false;
      });
    }
  }

  String _capitalise(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

  @override
  Widget build(BuildContext context) {
    final lang = context.watch<SettingsService>().languageCode;
    final d = widget.doctor;
    final details = _details;
    final phone = (d.phone != null && d.phone!.isNotEmpty) ? d.phone : details?.phone;
    final website = (d.website != null && d.website!.isNotEmpty) ? d.website : details?.website;
    final description = (d.description != null && d.description!.isNotEmpty)
        ? d.description
        : details?.description;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.85),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          shrinkWrap: true,
          children: [
            Text(d.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Row(
              children: [
                const Icon(Icons.star_rounded, size: 18, color: Colors.amber),
                const SizedBox(width: 4),
                Text('${d.rating.toStringAsFixed(1)} · ',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  AppText.t('reviews_count', lang)
                      .replaceFirst('{count}', d.reviewCount.toString()),
                  style: TextStyle(color: Theme.of(context).hintColor),
                ),
              ],
            ),
            if (d.address.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(d.address, style: TextStyle(color: Theme.of(context).hintColor)),
            ],
            if (description != null) ...[
              const SizedBox(height: 10),
              Text(description),
            ],
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () => DoctorFinderService.instance.openDirections(d),
                    icon: const Icon(Icons.directions_outlined, size: 18),
                    label: Text(AppText.t('directions', lang)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: phone != null ? () => DoctorFinderService.instance.call(d) : null,
                    icon: const Icon(Icons.call_outlined, size: 18),
                    label: Text(AppText.t('call', lang)),
                  ),
                ),
              ],
            ),
            if (website != null) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () => DoctorFinderService.instance.openWebsite(website),
                icon: const Icon(Icons.language, size: 18),
                label: Text(AppText.t('website', lang)),
              ),
            ],
            const SizedBox(height: 12),
            if (_loading)
              const Center(
                  child: Padding(padding: EdgeInsets.all(16), child: CircularProgressIndicator()))
            else if (_error != null)
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
            else if (details != null) ...[
              if (details.hours.isNotEmpty) ...[
                Text(AppText.t('opening_hours', lang),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                ...details.hours.map((h) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        children: [
                          SizedBox(width: 100, child: Text(_capitalise(h.day))),
                          Expanded(child: Text(h.hours)),
                        ],
                      ),
                    )),
                const SizedBox(height: 14),
              ],
              if (details.reviews.isNotEmpty) ...[
                Text(AppText.t('top_reviews', lang),
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 6),
                ...details.reviews.map((r) => Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(r.author,
                                      style: const TextStyle(fontWeight: FontWeight.w600)),
                                ),
                                if (r.rating != null) ...[
                                  const Icon(Icons.star_rounded, size: 16, color: Colors.amber),
                                  Text(r.rating!.toStringAsFixed(0)),
                                ],
                              ],
                            ),
                            if (r.date.isNotEmpty)
                              Text(r.date,
                                  style: TextStyle(
                                      fontSize: 12, color: Theme.of(context).hintColor)),
                            const SizedBox(height: 4),
                            Text(r.text),
                          ],
                        ),
                      ),
                    )),
              ],
              if (details.hours.isEmpty && details.reviews.isEmpty)
                Text(AppText.t('no_more_details', lang),
                    style: TextStyle(color: Theme.of(context).hintColor)),
            ],
          ],
        ),
      ),
    );
  }
}
