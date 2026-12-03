package com.kampotourism.destination;

import com.kampotourism.common.Slugs;
import com.kampotourism.media.MediaDtos.AdminImages;
import io.swagger.v3.oas.annotations.media.Schema;
import jakarta.validation.Valid;
import jakarta.validation.constraints.DecimalMax;
import jakarta.validation.constraints.DecimalMin;
import jakarta.validation.constraints.Digits;
import jakarta.validation.constraints.Email;
import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotBlank;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Pattern;
import jakarta.validation.constraints.Size;
import java.math.BigDecimal;
import java.time.Instant;
import java.util.List;
import java.util.Map;

/**
 * Admin API shapes: what editors send and what the admin UI reads back.
 * Records whose simple name also exists in another module carry an explicit {@code @Schema(name)}: springdoc
 * names schemas by simple class name, so without it one module's TranslationBody silently replaced another's
 * in /api-docs.
 */
public final class AdminDestinationDtos {

    /** A web address: http(s) only, no spaces. The length is limited separately by {@link #MAX_URL}. */
    static final String URL = "^https?://[^\\s]+$";
    static final String URL_MESSAGE = "must be an http(s) URL";
    /** Longest web address, matching the varchar(1000) website_url and map_url columns. */
    static final int MAX_URL = 1000;
    /** Social platforms the site knows how to label. */
    static final String PLATFORMS = "^(facebook|instagram|tiktok|telegram|youtube|x|whatsapp|tripadvisor|other)$";
    /** At most this many hand-picked related destinations (the page shows them as cards). */
    static final int MAX_RELATED = 4;

    private AdminDestinationDtos() {
    }

    @Schema(name = "DestinationHighlightBody")
    public record HighlightBody(@NotBlank @Size(max = 200) String title, @NotBlank @Size(max = 500) String text) {
    }

    /**
     * All visitor-facing text for one language, including the short label ({@code tag}) and the practical facts.
     * Plain text only; the frontend must never render it as HTML. The entrance fee amount and currency are
     * language-neutral and live on the destination; only {@code entranceFeeNote} is translated.
     */
    @Schema(name = "DestinationTranslationBody")
    public record TranslationBody(
            @NotBlank @Size(max = 200) String name,
            @Schema(description = "Short label shown above the name, e.g. \"Mountains & mist\"")
            @Size(max = 200) String tag,
            @NotBlank @Size(max = 500) String summary,
            @NotBlank @Size(max = 5000) String lead,
            @NotNull @Size(max = 20) List<@NotBlank @Size(max = 3000) String> description,
            @NotNull @Size(max = 10) List<@Valid HighlightBody> highlights,
            @NotNull @Size(max = 20) List<@NotBlank @Size(max = 300) String> tips,
            @Schema(description = "facts.distance, e.g. \"37 km from town\"") @Size(max = 120) String distance,
            @Schema(description = "facts.duration, e.g. \"Half a day\"") @Size(max = 120) String duration,
            @Schema(description = "facts.bestFor") @Size(max = 200) String bestFor,
            @Schema(description = "facts.bring") @Size(max = 200) String bring,
            @Schema(description = "facts.openingHours") @Size(max = 200) String openingHours,
            @Schema(description = "facts.bestSeason") @Size(max = 120) String bestSeason,
            @Schema(description = "facts.entranceFee.note") @Size(max = 300) String entranceFeeNote) {
    }

    @Schema(name = "DestinationSocialLink")
    public record SocialLinkBody(
            @NotBlank @Pattern(regexp = PLATFORMS,
                    message = "must be one of: facebook, instagram, tiktok, telegram, youtube, x, whatsapp, tripadvisor, other")
            String platform,
            @NotBlank @Size(max = MAX_URL) @Pattern(regexp = URL, message = URL_MESSAGE) String url) {
    }

    /** How visitors reach the place. Language-neutral. Blank values are stored as empty. */
    @Schema(name = "DestinationContact")
    public record ContactBody(
            @Size(max = 500) String address,
            @Size(max = 80) @Pattern(regexp = "^[0-9+() ./-]{6,80}$",
                    message = "may contain only digits, spaces and + ( ) - . /") String phone,
            @Email @Size(max = 254) String email,
            @Size(max = MAX_URL) @Pattern(regexp = URL, message = URL_MESSAGE) String website,
            @Schema(description = "Link to the place on a map (e.g. Google Maps)")
            @Size(max = MAX_URL) @Pattern(regexp = URL, message = URL_MESSAGE) String mapUrl,
            @Size(max = 10) List<@NotNull @Valid SocialLinkBody> socialLinks) {
    }

    @Schema(name = "CreateDestinationRequest")
    public record CreateDestinationRequest(
            @NotBlank @Size(max = 120) @Pattern(regexp = Slugs.PATTERN, message = "must be lower-case words joined by hyphens") String slug,
            @NotNull Long categoryId,
            @DecimalMin("-90.0") @DecimalMax("90.0") Double latitude,
            @DecimalMin("-180.0") @DecimalMax("180.0") Double longitude,
            @DecimalMin("0.00") @Digits(integer = 8, fraction = 2) BigDecimal entranceFee,
            @Pattern(regexp = "^[A-Z]{3}$", message = "must be a 3-letter currency code such as USD") String entranceFeeCurrency,
            boolean featured,
            @Min(0) @Max(100000) int sortOrder,
            @Schema(description = "Optional contact details") @Valid ContactBody contact,
            @NotNull @Valid TranslationBody translation) {
    }

    /** {@code version} must match the current one, otherwise someone else edited it first (409). */
    @Schema(name = "UpdateDestinationRequest")
    public record UpdateDestinationRequest(
            @NotBlank @Size(max = 120) @Pattern(regexp = Slugs.PATTERN, message = "must be lower-case words joined by hyphens") String slug,
            @NotNull Long categoryId,
            @DecimalMin("-90.0") @DecimalMax("90.0") Double latitude,
            @DecimalMin("-180.0") @DecimalMax("180.0") Double longitude,
            @DecimalMin("0.00") @Digits(integer = 8, fraction = 2) BigDecimal entranceFee,
            @Pattern(regexp = "^[A-Z]{3}$", message = "must be a 3-letter currency code such as USD") String entranceFeeCurrency,
            boolean featured,
            @Min(0) @Max(100000) int sortOrder,
            @Schema(description = "Replaces all contact details. Leave out (null) to keep the stored ones unchanged.")
            @Valid ContactBody contact,
            @NotNull Long version) {
    }

    /** The complete image set: one optional cover and an ordered gallery of media ids. */
    @Schema(name = "DestinationImagesRequest")
    public record ImagesRequest(Long cover, @Size(max = 30) List<Long> gallery) {
    }

    /** The complete, ordered list of hand-picked related destinations. An empty list restores the automatic choice. */
    @Schema(name = "DestinationRelatedRequest")
    public record RelatedRequest(@NotNull @Size(max = MAX_RELATED) List<@NotNull Long> destinationIds) {
    }

    /** A hand-picked related destination as the admin UI lists it. */
    @Schema(name = "AdminRelatedDestination")
    public record RelatedDestinationRef(Long id, String slug, String name, boolean published) {
    }

    public record AdminDestinationSummary(Long id, String slug, String name, Long categoryId, boolean published,
                                          boolean featured, int sortOrder, Instant updatedAt,
                                          List<String> languages) {
    }

    public record AdminDestinationDetail(Long id, long version, String slug, Long categoryId, Double latitude,
                                         Double longitude, BigDecimal entranceFee, String entranceFeeCurrency,
                                         boolean featured, boolean published, int sortOrder, Instant updatedAt,
                                         AdminImages images, Map<String, TranslationBody> translations,
                                         ContactBody contact,
                                         @Schema(description = "Hand-picked related destinations in display order; "
                                                 + "empty means the public page picks them automatically")
                                         List<RelatedDestinationRef> related) {
    }
}
