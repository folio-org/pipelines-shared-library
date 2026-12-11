package org.folio.utilities

import com.cloudbees.groovy.cps.NonCPS

import java.time.OffsetDateTime
import java.time.format.DateTimeParseException
import java.util.regex.Matcher

/**
 * Helpers for working with folio-module-sidecar versions and ECR image tags.
 *
 * Two decisions in the Eureka create flow depend on which sidecar line is deployed:
 * <ul>
 *   <li>which ECR image to use when SC_NATIVE is on (it must belong to the line pinned by the platform descriptor,
 *   not simply be the most recent push);</li>
 *   <li>whether the sidecar needs MOD_USERS_KEYCLOAK_URL (older lines do not discover mod-users-keycloak dynamically).</li>
 * </ul>
 * All methods are static, side-effect free and @NonCPS so they can be unit tested without a Jenkins runtime.
 */
class SidecarImages implements Serializable {

  /**
   * First sidecar major version that discovers mod-users-keycloak dynamically (MODSIDECAR-211).
   * Observed: 3.0.24 dials mod-users-keycloak:8081 when MOD_USERS_KEYCLOAK_URL is missing and every permission
   * lookup times out; 4.1.0 works on edev without the variable.
   */
  static final int DYNAMIC_DISCOVERY_MIN_MAJOR = 4

  private static final String NATIVE_TAG_MARKER = '-native.'

  /**
   * Extracts the major version from a sidecar version or image tag, e.g. '4.1.0-SNAPSHOT.2488' or '3.0.24-native.abc123'.
   *
   * @return the major version, or null when the value does not start with a semantic version (e.g. 'latest', null)
   */
  @NonCPS
  static Integer majorVersion(String version) {
    Matcher matcher = (version ?: '') =~ /^(\d+)\.\d+/
    return matcher.find() ? Integer.valueOf(matcher.group(1)) : null
  }

  /**
   * Decides whether the sidecar needs MOD_USERS_KEYCLOAK_URL to find mod-users-keycloak.
   *
   * @param version         sidecar version that is going to be deployed
   * @param fallbackIfUnknown answer to use when the version cannot be parsed
   */
  @NonCPS
  static boolean requiresUsersKeycloakUrl(String version, boolean fallbackIfUnknown) {
    Integer major = majorVersion(version)
    return major == null ? fallbackIfUnknown : major < DYNAMIC_DISCOVERY_MIN_MAJOR
  }

  /**
   * Builds the ordered list of image tag prefixes that are acceptable for a pinned sidecar version:
   * the exact major.minor line first, then the whole major. '4.1.0-SNAPSHOT.2488' gives ['4.1.', '4.'].
   *
   * @return prefixes in order of preference, or an empty list when the version cannot be parsed
   */
  @NonCPS
  static List<String> tagPrefixes(String version) {
    Matcher matcher = (version ?: '') =~ /^(\d+)\.(\d+)/
    if (!matcher.find()) {
      return []
    }
    return ["${matcher.group(1)}.${matcher.group(2)}.".toString(), "${matcher.group(1)}.".toString()]
  }

  /**
   * Picks the most recently pushed native sidecar tag from an ECR listing.
   *
   * The listing is the text output of
   * {@code aws ecr describe-images --query 'imageDetails[*].[imagePushedAt,imageTags[0]]' --output text}:
   * one "pushedAt&lt;whitespace&gt;tag" pair per line, "None" for untagged images. The sort is done here because
   * the AWS CLI applies --query to every result page separately, so a server-side sort_by is only per page.
   *
   * @param listing     raw command output
   * @param tagPrefixes prefixes tried in order; the first prefix that matches any native image wins.
   *                    An empty list means "any native image".
   * @return the newest matching tag, or null when nothing matches
   */
  @NonCPS
  static String latestNativeTag(String listing, List<String> tagPrefixes = []) {
    List<List> images = []
    (listing ?: '').readLines().each { String line ->
      String[] parts = line.trim().split(/\s+/)
      if (parts.length < 2) {
        return
      }
      String tag = parts[1]
      if (tag == 'None' || !tag.contains(NATIVE_TAG_MARKER)) {
        return
      }
      images << [toEpochMillis(parts[0]), tag]
    }

    List<String> prefixes = tagPrefixes ?: ['']
    for (String prefix : prefixes) {
      List<List> matching = images.findAll { (it[1] as String).startsWith(prefix) }
      if (matching) {
        // max() keeps the first of equal timestamps; reverse so the later line wins a tie
        return matching.reverse().max { it[0] as Long }[1] as String
      }
    }
    return null
  }

  /**
   * Parses the pushedAt column. AWS CLI v2 prints ISO-8601 with an offset; CLI v1 may print epoch seconds.
   */
  @NonCPS
  private static long toEpochMillis(String raw) {
    try {
      return OffsetDateTime.parse(raw).toInstant().toEpochMilli()
    } catch (DateTimeParseException ignored) {
      try {
        return (new BigDecimal(raw) * 1000).longValue()
      } catch (NumberFormatException ignoredAsWell) {
        throw new IllegalArgumentException("Unsupported ECR imagePushedAt value: '${raw}'")
      }
    }
  }
}
