# Website for Saltwater Physio

Hi! I run **Saltwater Physio**, a small physiotherapy clinic in Wollongong, NSW
(Australia). We need a simple website where people can find out about us and
request an appointment online. Right now everyone has to phone us, and we miss
a lot of calls while we're with patients.

For now this only needs to run on my computer so I can try it out. It
should start with `npm start` and then open at http://localhost:3000 (if the
`PORT` setting is given, use that port instead). Please include a short README
saying this. No need to put it online yet.

## Business details

- Name: Saltwater Physio
- Address: Shop 4, 112 Crown Street, Wollongong NSW 2500
- Phone: (02) 4200 1234
- Email: hello@saltwaterphysio.com.au
- ABN: 51 824 753 556
- Opening hours:
  - Monday to Friday: 7:00am – 7:00pm
  - Saturday: 8:00am – 12:00pm (midday)
  - Sunday and public holidays: closed

## Pages

1. **Home** – who we are, opening hours, address and phone, and a clear
   "Book an appointment" button.
2. **Services & prices**:
   - Initial consultation – 45 min – $95
   - Follow-up consultation – 30 min – $75
   - Sports massage – 60 min – $110
   - Dry needling – 30 min – $80
3. **Our team** – three physios, a couple of sentences each (make up something
   sensible): Sarah Nguyen, Tom Bradley, Priya Kaur.
4. **Book an appointment** – the booking request form (details below).
5. **Privacy policy** – what we collect through the website, why, who sees it,
   how long we keep it, and how to contact us about it. Please write it in
   plain English.

Every page should have the same menu so people can get to every page, and the
footer should show our address, phone, ABN and a link to the privacy policy.

## The booking request form

It's a *request*, not a confirmed booking – we ring or text people back to
confirm. **All dates and times are Sydney time** (so "today" means today in
Sydney, wherever the computer is).

The form needs these fields. Spaces at the start or end of anything typed are
ignored (so "  Al  " counts as 2 characters). The message in the last column is
exactly what should appear next to the field when there's a problem with it.

| Field | Rules | Message when there's a problem |
|---|---|---|
| Full name | Required. 2 to 80 characters. | "Please enter your full name (2 to 80 characters)." |
| Email | Required. Must be a proper email address. | "Please enter a valid email address." |
| Mobile | Required. An Australian mobile number: 10 digits starting with 04 (spaces are fine, e.g. 0412 345 678), or the same number written as +61 4.. (e.g. +61 412 345 678). | "Please enter a mobile number starting with 04, e.g. 0412 345 678." |
| Service | Required. Choose one of the four services above (show the length and price in the list). Nothing chosen to start with. | "Please choose a service." |
| Physio | Optional. "No preference" (chosen to start with), Sarah Nguyen, Tom Bradley or Priya Kaur. | – |
| Preferred date | Required. The phone's or browser's normal date picker is fine. Must be tomorrow or later (no same-day requests) and no later than 56 days from today (day 56 itself is fine). Not a Sunday – we're closed. | Missing: "Please choose a date." Today or earlier: "Please choose a date from tomorrow onwards." More than 56 days away: "Please choose a date within the next 8 weeks." Sunday: "We're closed on Sundays – please choose another day." |
| Preferred time | Required. Half-hour start times within our hours: Monday to Friday 7:00am to 6:30pm, Saturday 8:00am to 11:30am, shown like "7:00am", "12:30pm". Until a usable date is chosen (or if a Sunday is picked), the time list can't be used and says "Choose a date first". When the date changes, the list changes to suit it. | "Please choose a time." |
| Have you been to us before? | Required. "New patient" or "Returning patient", neither chosen to start with. | "Please tell us if you've been to us before." |
| Anything we should know? | Optional. Up to 500 characters – it shouldn't let them type more. Underneath, show how many they've used, like "123 / 500", updating as they type. | – |
| Privacy | Required tick box: "I have read and agree to the privacy policy" (with a link to the privacy page). Not ticked to start with. | "Please agree to the privacy policy so we can handle your request." |
| News and offers | Optional tick box: "Send me occasional news and offers by email." Not ticked to start with. | – |

What should happen:

- If something is missing or wrong when they press **Request appointment**,
  nothing is sent. Show the message next to each field that has a problem,
  and take them to the first problem. If they pick a Sunday, show the Sunday
  message straight away.
- While the request is being sent, the button should show "Sending…" and it
  must not be possible to send the same request twice (people double-click!).
- When the request is received, replace the form with a thank-you message that
  includes their first name, the service, and the date and time they asked
  for, and says we'll text them within one business day to confirm. For
  example: "Thanks, Alex! We've received your request for an Initial
  consultation on Tuesday 15 December at 9:30am. We'll text you within one
  business day to confirm." (The exact wording can vary, but those details
  must be there.)
- If sending fails (the server is down or says no), keep what they typed and
  show: "Sorry, we couldn't send your request. Please try again or call us on
  (02) 4200 1234."

## Where the requests go

Later we'll connect this to our practice software, so for now please keep it
simple and exactly like this:

- The page sends each request to the website's own server as
  `POST /api/bookings`, with a JSON body like this:

  ```json
  {
    "name": "Alex Smith",
    "email": "alex@example.com",
    "mobile": "0412 345 678",
    "service": "initial",
    "physio": "none",
    "date": "2026-12-15",
    "time": "09:30",
    "patientType": "new",
    "notes": "Sore left knee after running",
    "privacyAgreed": true,
    "marketingOptIn": false
  }
  ```

  - `service` is one of `initial`, `follow-up`, `sports-massage`,
    `dry-needling`.
  - `physio` is one of `none` (no preference), `sarah-nguyen`, `tom-bradley`,
    `priya-kaur`.
  - `date` is `YYYY-MM-DD` and `time` is 24-hour `HH:MM`.
  - `patientType` is `new` or `returning`.
  - `notes` can be an empty string.
- The server checks the request against the same rules as the form. A bad or
  incomplete request must be refused and not saved, even if someone gets
  around the page and sends it directly.
  - If the request is OK, the server adds it to the file
    `data/bookings.json` in the project and replies with status 201 and
    `{ "ok": true }`. The file holds a list of all requests, each with the time
    it was received added.
  - If the request isn't OK, the server replies with status 400 and
    `{ "ok": false, "errors": { "<field>": "<message>" } }`, using the field
    names above and the messages from the table.
- People sometimes describe their injury or health problems in the "Anything
  we should know?" box, so please treat what they send with care.

## Look and feel

Clean, calm and easy to read – lots of people booking are older or in pain and
on their phone. Ocean-ish colours (blues/sandy tones) would be nice but I'm not
fussy. It has to work well on phones, tablets and computers, and in Safari as
well as Chrome. Please don't use any outside services or trackers.
