package com.cloak.server.common.web;

import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import java.io.IOException;
import org.springframework.security.core.AuthenticationException;
import org.springframework.security.oauth2.core.OAuth2AuthenticationException;
import org.springframework.security.oauth2.server.resource.InvalidBearerTokenException;
import org.springframework.security.oauth2.server.resource.web.BearerTokenAuthenticationEntryPoint;
import org.springframework.security.web.AuthenticationEntryPoint;
import tools.jackson.databind.json.JsonMapper;

/**
 * Emits the standard {@link WrappedResponse} envelope for 401 responses. Spring Security raises
 * authentication failures in the filter chain before the dispatcher, so {@link
 * GlobalExceptionHandler} never sees them — this entry point serialises the same envelope (code
 * {@code UNAUTHORIZED}). Spring's bearer entry point sets {@code WWW-Authenticate} first (RFC
 * 6750): {@code Bearer} with no token, {@code invalid_token} with one that failed, described only
 * as "Invalid token", never which check failed (keel-keycloak:tokens-and-clients §7).
 */
public class ApiAuthenticationEntryPoint implements AuthenticationEntryPoint {

  private final JsonMapper jsonMapper;
  private final BearerTokenAuthenticationEntryPoint bearer =
      new BearerTokenAuthenticationEntryPoint();

  /**
   * Creates the entry point with the Boot-provided {@link JsonMapper} for envelope serialisation.
   */
  public ApiAuthenticationEntryPoint(JsonMapper jsonMapper) {
    this.jsonMapper = jsonMapper;
  }

  @Override
  public void commence(
      HttpServletRequest request,
      HttpServletResponse response,
      AuthenticationException authException)
      throws IOException {
    // Any OAuth2 failure (a bad token, or a malformed one Spring would call invalid_request)
    // becomes invalid_token: a 401 that never says which check failed.
    bearer.commence(
        request,
        response,
        authException instanceof OAuth2AuthenticationException
            ? new InvalidBearerTokenException("Invalid token")
            : authException);
    SecurityErrorResponses.write(
        response,
        jsonMapper,
        HttpServletResponse.SC_UNAUTHORIZED,
        ApiError.of("UNAUTHORIZED", "Authentication required"));
  }
}
