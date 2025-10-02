# NFC Passport Reader Setup Instructions

## Step 1: Add NFCPassportReader Dependency

1. Open your Xcode project
2. Go to **File → Add Package Dependencies**
3. Enter this URL: `https://github.com/AndyQ/NFCPassportReader.git`
4. Click **Add Package**
5. Select **NFCPassportReader** and click **Add Package**

## Step 2: Update Info.plist

The `Info.plist.template` file has been updated with NFC capabilities. Copy the contents to your actual `Info.plist` file or use the template as a reference.

## Step 3: Update Entitlements

The `ProveKit_iOS.entitlements` file has been updated with NFC capabilities.

## Step 4: Build and Test

1. Build the project (⌘+B)
2. Run on a physical iPhone (NFC doesn't work in simulator)
3. Test with a passport that has NFC capability

## Usage

1. Enter your MRZ key in the text field
2. Tap "Scan Passport NFC"
3. Hold iPhone near the passport's NFC chip
4. View the extracted DG1 and SOD raw data arrays

## MRZ Key Format

MRZ Key = PassportNumber + DOB + ExpiryDate

Example:

- Passport: "123456789"
- DOB: "01/01/90" → "900101"
- Expiry: "01/01/25" → "250101"
- MRZ Key: `123456789900101250101`

## What You'll Get

- **DG1 Array**: Raw byte array of Machine Readable Zone data
- **SOD Array**: Raw byte array of Security Object Document data
- **Logs**: Detailed logging in the app's activity log
- **Detailed View**: Tap "View Detailed Results" to see formatted data

The implementation focuses on raw data extraction without parsing, exactly as requested.
