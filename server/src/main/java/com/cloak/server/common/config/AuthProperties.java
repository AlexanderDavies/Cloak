package com.cloak.server.common.config;

import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * Typed auth config bound from {@code cloak.auth.*}: the OIDC issuer the token's {@code iss} must
 * equal, the realm's key URL (JWKS) the signature is checked against, and the required audience.
 * Issuer and key URL are separate so the server makes no discovery call to Keycloak at start.
 */
@ConfigurationProperties(prefix = "cloak.auth")
public record AuthProperties(String issuerUri, String jwkSetUri, String audience) {}
