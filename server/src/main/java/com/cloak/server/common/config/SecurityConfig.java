package com.cloak.server.common.config;

import com.cloak.server.common.web.ApiAccessDeniedHandler;
import com.cloak.server.common.web.ApiAuthenticationEntryPoint;
import java.util.List;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.oauth2.core.OAuth2TokenValidator;
import org.springframework.security.oauth2.jose.jws.SignatureAlgorithm;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtClaimNames;
import org.springframework.security.oauth2.jwt.JwtClaimValidator;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.JwtIssuerValidator;
import org.springframework.security.oauth2.jwt.JwtTimestampValidator;
import org.springframework.security.oauth2.jwt.JwtValidators;
import org.springframework.security.oauth2.jwt.NimbusJwtDecoder;
import org.springframework.security.web.SecurityFilterChain;

/**
 * Stateless JWKS resource-server security. Validates Keycloak access tokens locally against the
 * realm's JWKS (issuer + audience) — never introspection, never plaintext. All endpoints require a
 * valid token except the actuator health probe.
 */
@Configuration
@EnableConfigurationProperties(AuthProperties.class)
public class SecurityConfig {

  @Bean
  SecurityFilterChain filterChain(
      HttpSecurity http,
      ApiAuthenticationEntryPoint authenticationEntryPoint,
      ApiAccessDeniedHandler accessDeniedHandler,
      AuthProperties auth)
      throws Exception {
    http.csrf(csrf -> csrf.disable())
        .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
        .authorizeHttpRequests(
            a -> a.requestMatchers("/actuator/health").permitAll().anyRequest().authenticated())
        // A refused token answers through the same handlers as a missing one: the envelope
        // (keel-spring-boot:api-and-errors §14.3).
        .oauth2ResourceServer(
            o ->
                o.jwt(jwt -> {})
                    // RFC 9728's /.well-known/oauth-protected-resource, which Spring serves open
                    // and every 401 points to: name the realm, and claim plain bearer tokens (its
                    // default says certificate-bound, which Keycloak does not issue here).
                    .protectedResourceMetadata(
                        metadata ->
                            metadata.protectedResourceMetadataCustomizer(
                                m ->
                                    m.authorizationServer(auth.issuerUri())
                                        .tlsClientCertificateBoundAccessTokens(false)))
                    .authenticationEntryPoint(authenticationEntryPoint)
                    .accessDeniedHandler(accessDeniedHandler))
        .exceptionHandling(
            e ->
                e.authenticationEntryPoint(authenticationEntryPoint)
                    .accessDeniedHandler(accessDeniedHandler));
    return http.build();
  }

  @Bean
  JwtDecoder jwtDecoder(AuthProperties props) {
    // Keys from the key URL, never discovery: no call to Keycloak until the first token.
    // RS256 only (keel-keycloak:tokens-and-clients §3), stated rather than left to the default.
    NimbusJwtDecoder decoder =
        NimbusJwtDecoder.withJwkSetUri(props.jwkSetUri())
            .jwsAlgorithm(SignatureAlgorithm.RS256)
            .build();
    // A token with no aud at all fails here too, rather than throwing.
    OAuth2TokenValidator<Jwt> audience =
        new JwtClaimValidator<List<String>>(
            JwtClaimNames.AUD, aud -> aud != null && aud.contains(props.audience()));
    // Spring's defaults (token type, mTLS thumbprint) plus iss, exp and nbf with the stated skew.
    decoder.setJwtValidator(
        JwtValidators.createDefaultWithValidators(
            List.of(
                new JwtIssuerValidator(props.issuerUri()),
                new JwtTimestampValidator(props.clockSkew()),
                audience)));
    return decoder;
  }
}
