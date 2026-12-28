class RiderSignupDetails {
  const RiderSignupDetails({
    required this.firstName,
    required this.lastName,
    required this.phoneNumber,
  });

  final String firstName;
  final String lastName;
  final String phoneNumber;

  Map<String, String> toMap() => {
    'firstName': firstName,
    'lastName': lastName,
    'phoneNumber': phoneNumber,
  };

  static RiderSignupDetails? fromExtra(Object? value) {
    if (value is! Map) return null;
    final first = value['firstName'];
    final last = value['lastName'];
    final phone = value['phoneNumber'];
    if (first is! String || last is! String || phone is! String) return null;
    return RiderSignupDetails(
      firstName: first,
      lastName: last,
      phoneNumber: phone,
    );
  }
}
