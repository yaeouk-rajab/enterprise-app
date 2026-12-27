package com.enterpriseapp.procureflow.user;

import java.util.List;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.ApplicationArguments;
import org.springframework.boot.ApplicationRunner;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.security.crypto.password.PasswordEncoder;
import org.springframework.stereotype.Component;
import org.springframework.transaction.annotation.Transactional;

/**
 * Closes the accounts that {@code V2__seed_reference_data.sql} creates with a public password,
 * wherever demo accounts are not wanted. The migration is already shipped and cannot be edited, so
 * this runs at startup instead. An account whose password has been changed is left alone.
 *
 * <p>With {@code app.demo-accounts.admin-password} set, the seeded admin gets that password and
 * stays usable, so a new deployment still has an administrator.
 */
@Component
@ConditionalOnProperty(name = "app.demo-accounts.enabled", havingValue = "false")
public class DemoAccountsGuard implements ApplicationRunner {

  static final String PUBLIC_PASSWORD = "Password123!";
  static final String ADMIN_EMAIL = "admin@procureflow.test";
  static final List<String> EMAILS =
      List.of(
          ADMIN_EMAIL,
          "manager@procureflow.test",
          "procurement@procureflow.test",
          "finance@procureflow.test",
          "employee@procureflow.test");
  private static final int MIN_ADMIN_PASSWORD_LENGTH = 12;
  private static final Logger log = LoggerFactory.getLogger(DemoAccountsGuard.class);

  private final UserRepository users;
  private final PasswordEncoder passwordEncoder;
  private final String adminPassword;

  public DemoAccountsGuard(
      UserRepository users,
      PasswordEncoder passwordEncoder,
      @Value("${app.demo-accounts.admin-password:}") String adminPassword) {
    if (!adminPassword.isEmpty()
        && (adminPassword.length() < MIN_ADMIN_PASSWORD_LENGTH
            || adminPassword.equals(PUBLIC_PASSWORD))) {
      throw new IllegalStateException(
          "BOOTSTRAP_ADMIN_PASSWORD must be at least 12 characters and not the demo password");
    }
    this.users = users;
    this.passwordEncoder = passwordEncoder;
    this.adminPassword = adminPassword;
  }

  @Override
  @Transactional
  public void run(ApplicationArguments args) {
    EMAILS.forEach(email -> users.findByEmailIgnoreCase(email).ifPresent(this::close));
  }

  private void close(User user) {
    if (!passwordEncoder.matches(PUBLIC_PASSWORD, user.getPasswordHash())) {
      return;
    }
    if (ADMIN_EMAIL.equalsIgnoreCase(user.getEmail()) && !adminPassword.isEmpty()) {
      user.setPasswordHash(passwordEncoder.encode(adminPassword));
      user.setActive(true);
      log.info("Set the bootstrap password on {}", user.getEmail());
    } else if (user.isActive()) {
      user.setActive(false);
      log.info("Deactivated demo account {}", user.getEmail());
    }
  }
}
