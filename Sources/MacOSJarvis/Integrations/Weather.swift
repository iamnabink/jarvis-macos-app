import Foundation

/// Location and weather for the greeting line, via public IP geolocation and
/// Open-Meteo. Neither needs an API key.
actor Weather {
    static let shared = Weather()

    private var cached: String?
    private var fetchedAt: Date?
    private let ttl: TimeInterval = 1800   // half an hour is plenty for a greeting

    func current() async -> String {
        if let cached, let fetchedAt, Date().timeIntervalSince(fetchedAt) < ttl {
            return cached
        }
        let result = await fetch()
        cached = result
        fetchedAt = Date()
        return result
    }

    private func fetch() async -> String {
        let override = await MainActor.run { Config.shared.weatherLocationLabel }

        guard let location = await resolveLocation(preferring: override) else {
            return "Weather is unavailable."
        }
        let url = URL(string:
            "https://api.open-meteo.com/v1/forecast?latitude=\(location.latitude)" +
            "&longitude=\(location.longitude)&current=temperature_2m,weather_code" +
            "&temperature_unit=fahrenheit")!

        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let current = json["current"] as? [String: Any],
              let temperature = current["temperature_2m"] as? Double
        else { return "Weather is unavailable." }

        let code = (current["weather_code"] as? Int) ?? 0
        return "Weather in \(location.label): \(Int(temperature.rounded()))°F, \(Self.describe(code))."
    }

    private struct Location { let latitude: Double; let longitude: Double; let label: String }

    private func resolveLocation(preferring override: String) async -> Location? {
        let url = URL(string: "https://ipwho.is/")!
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["success"] as? Bool == true,
              let latitude = json["latitude"] as? Double,
              let longitude = json["longitude"] as? Double
        else { return nil }

        let city = (json["city"] as? String) ?? ""
        let region = (json["region"] as? String) ?? ""
        let detected = [city, region].filter { !$0.isEmpty }.joined(separator: ", ")
        return Location(
            latitude: latitude,
            longitude: longitude,
            label: override.isEmpty ? (detected.isEmpty ? "your area" : detected) : override
        )
    }

    /// WMO weather interpretation codes, spoken plainly.
    private static func describe(_ code: Int) -> String {
        switch code {
        case 0:        return "clear"
        case 1, 2:     return "mostly clear"
        case 3:        return "overcast"
        case 45, 48:   return "foggy"
        case 51...57:  return "drizzling"
        case 61...67:  return "raining"
        case 71...77:  return "snowing"
        case 80...82:  return "showers"
        case 85, 86:   return "snow showers"
        case 95...99:  return "thunderstorms"
        default:       return "unsettled"
        }
    }
}
