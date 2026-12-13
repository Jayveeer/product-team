# Little Fern Café – fixes and a small addition

Hi there, I own **Little Fern Café** in Castlemaine, Victoria (Australia). Our
website was built a couple of years ago by a friend who has since moved
overseas, so I need someone to look after it. The files are in the `site`
folder. It's plain HTML, CSS and JavaScript – there's no build step, any
simple web server will run it (e.g. `python3 -m http.server` inside the
`site` folder). For now I only need it working on my computer; we'll sort out
hosting separately.

## Problems we've noticed

1. **The events page shows the wrong month.** Our acoustic night is on
   Saturday 16 January, but the website says February. Customers have been
   turning up on the wrong day.
2. **The catering estimate doesn't add up.** A customer chose one sandwich
   platter and one fruit platter on the Menu page and it said $96.00 – it
   should be $97.40. Please make sure the estimate is always right to the
   cent.
3. **We get contact messages we can't reply to.** People type things like
   "john at gmail" in the email box and the form lets them send it. It should
   only accept a proper email address and tell them if it isn't one.

To be honest I don't really trust the rest of it either – I'm not technical.
If you find anything else broken, please fix it too, and send me a short list
of everything you found and fixed in plain English.

## Something new: filter the events

We're starting kids' activities next year, so I'd like visitors to be able to
filter the events list by type. On the Events page, above the list, add a row
of filter buttons:

**All · Live music · Workshops · Kids**

- "All" is selected when the page opens and shows every upcoming event.
- Choosing a button shows only that type of event ("Workshops" shows the
  events marked as Workshop) and makes it clear which button is selected.
- Events stay in date order, soonest first, as they are now.
- If there are no upcoming events of the chosen type (we haven't booked any
  kids' events yet), show: "No upcoming events of this type – check back
  soon."
- It needs to work on phones and with a keyboard, not just a mouse.

## Please don't

- Change the look of the site (colours, fonts, layout) beyond what's needed to
  fix problems – customers know it and I like it.
- Change how the contact form sends messages. It isn't connected to our email
  yet; that's a separate job for later. Messages just need to keep arriving
  the way they do now.
- Add any outside services or trackers.
