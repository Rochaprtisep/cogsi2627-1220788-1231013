package com.example.bookstore.metrics;

import com.example.bookstore.repository.BookRepository;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import org.springframework.stereotype.Component;

import java.util.function.Supplier;

/**
 * Application-specific (business) metrics of the Bookstore, registered with Micrometer.
 * They are exposed at {@code /actuator/prometheus} together with the metrics that
 * Spring Boot Actuator provides automatically (HTTP, JVM, HikariCP, ...).
 *
 * <p>Names in Prometheus format:
 * <ul>
 *   <li>{@code bookstore_orders_placed_total}    - counter of orders placed (created)</li>
 *   <li>{@code bookstore_orders_paid_total}      - counter of paid orders</li>
 *   <li>{@code bookstore_orders_cancelled_total} - counter of cancelled orders</li>
 *   <li>{@code bookstore_catalog_books}          - gauge with the number of books in the database</li>
 *   <li>{@code bookstore_order_processing_seconds_*} - timer (histogram) of the time to create an order</li>
 * </ul>
 */
@Component
public class BookstoreMetrics {

    private final Counter ordersCreated;
    private final Counter ordersPaid;
    private final Counter ordersCancelled;
    private final Timer orderProcessing;

    /**
     * Registers the Bookstore meters.
     *
     * @param registry the Micrometer registry provided by Spring Boot
     * @param books    the book repository, read by the catalog gauge on every scrape
     */
    public BookstoreMetrics(MeterRegistry registry, BookRepository books) {
        ordersCreated = Counter.builder("bookstore.orders.placed")
                .description("Number of orders created")
                .register(registry);
        ordersPaid = Counter.builder("bookstore.orders.paid")
                .description("Number of orders marked as paid")
                .register(registry);
        ordersCancelled = Counter.builder("bookstore.orders.cancelled")
                .description("Number of orders cancelled")
                .register(registry);
        orderProcessing = Timer.builder("bookstore.order.processing")
                .description("Time taken to create and persist an order")
                .publishPercentileHistogram()
                .register(registry);
        Gauge.builder("bookstore.catalog.books", books, BookRepository::count)
                .description("Number of books in the catalog")
                .register(registry);
    }

    /** Increments the created-orders counter. */
    public void orderCreated() {
        ordersCreated.increment();
    }

    /** Increments the paid-orders counter. */
    public void orderPaid() {
        ordersPaid.increment();
    }

    /** Increments the cancelled-orders counter. */
    public void orderCancelled() {
        ordersCancelled.increment();
    }

    /**
     * Runs the given action and records how long it took in the order-processing timer.
     *
     * @param action the work to time
     * @param <T>    the result type
     * @return the action's result
     */
    public <T> T timeOrderProcessing(Supplier<T> action) {
        return orderProcessing.record(action);
    }
}
