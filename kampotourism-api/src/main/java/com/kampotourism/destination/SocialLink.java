package com.kampotourism.destination;

/** One social-media link of a destination, e.g. ("facebook", "https://facebook.com/..."). Stored as JSON. */
public record SocialLink(String platform, String url) {
}
