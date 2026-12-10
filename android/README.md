# KAMPZA Rider Android companion

This Android companion wraps the existing KAMPZA Delivery Partner dashboard and runs a native Android foreground location service while the rider is online. The service continues to submit authenticated GPS updates when the WebView is backgrounded, subject to Android location permission, battery policy, connectivity and the user not force-stopping the app.

## Build

A GitHub Actions workflow builds a debug APK when Android source changes or when manually dispatched:
- GitHub repository → Actions → Build KAMPZA Rider Android app
- Download the `kampza-rider-android` artifact after the workflow succeeds.

Install the APK on the rider's Android phone, open KAMPZA Rider, sign in, approve location permission, and keep the persistent KAMPZA tracking notification enabled. Riders can stop sharing by going offline in the dashboard.

## Notes

- This is a foreground location service, not a promise of tracking after force-stop, uninstall, revoked permissions, device shutdown, or manufacturer battery-killer restrictions.
- The service uses the rider's authenticated Supabase session and refreshes its access token while running.
- Road routes use the public OSRM demo endpoint over OpenStreetMap data. It is suitable for low-volume evaluation, not a guaranteed production SLA. For higher production traffic, deploy a self-hosted OSRM/Valhalla service or configure a commercial routing provider.
