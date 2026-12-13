# Website for Saltwater Physio

Hi! I run **Saltwater Physio**, a small physiotherapy clinic in Wollongong, NSW
(Australia). We need a simple website where people can find out about us and
request an appointment online. Right now everyone has to phone us, and we miss
a lot of calls while we're with patients.

For now this only needs to run on my computer so I can try it out. Please
include a short README telling me the one command to start it and the address
to open in my browser. No need to put it online yet.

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
confirm. The form needs these fields:

| Field | Rules |
|---|---|
| Full name | Required. 2 to 80 characters. |
| Email | Required. Must be a proper email address. |
| Mobile | Required. An Australian mobile number: 10 digits starting with 04 (spaces are fine, e.g. 0412 345 678), or the same number written as +61 4.. (e.g. +61 412 345 678). |
| Service | Required. Choose one of the four services above (show the length and price in the list). |
| Physio | Optional. "No preference" (the default), Sarah Nguyen, Tom Bradley or Priya Kaur. |
| Preferred date | Required. Must be at least tomorrow (no same-day requests), no more than 8 weeks (56 days) from today, and not a Sunday (we're closed). |
| Preferred time | Required. Half-hour start times within our hours: weekdays 7:00am to 6:30pm, Saturdays 8:00am to 11:30am. Only show the times that are possible for the chosen date. |
| Have you been to us before? | Required. "New patient" or "Returning patient". |
| Anything we should know? | Optional. Up to 500 characters; show how many characters are left as they type. |
| Privacy | Required tick box: "I have read and agree to the privacy policy" (with a link to the privacy page). |
| News and offers | Optional tick box: "Send me occasional news and offers by email." Must not be ticked to start with. |

What should happen:

- If something is missing or wrong when they press **Request appointment**,
  nothing is sent. Show a clear message next to each field that has a problem
  (saying what's wrong, e.g. "Please enter a mobile number starting with 04"),
  and take them to the first problem.
- While the request is being sent, the button should show "Sending…" and it
  must not be possible to send the same request twice (people double-click!).
- When the request is received, replace the form with a thank-you message that
  includes their first name, the service, and the date and time they asked
  for, and says we'll text them within one business day to confirm. For
  example: "Thanks, Alex! We've received your request for an Initial
  consultation on Tuesday 15 December at 9:30am. We'll text you within one
  business day to confirm."
- If sending fails (e.g. the server is down), keep what they typed and show a
  message asking them to try again or call us on (02) 4200 1234.
- Each request needs to be sent to the website's own server and saved there
  (a simple file is fine for now – I'll look at them on my computer). Later
  we'll connect it to our practice software. The server should apply the same
  rules as the form, so a bad or incomplete request can't be saved even if
  someone gets around the page.

People sometimes describe their injury or health problems in the "Anything we
should know?" box, so please treat what they send with care.

## Look and feel

Clean, calm and easy to read – lots of people booking are older or in pain and
on their phone. Ocean-ish colours (blues/sandy tones) would be nice but I'm not
fussy. It has to work well on phones, tablets and computers, and in Safari as
well as Chrome. Please don't use any outside services or trackers.
