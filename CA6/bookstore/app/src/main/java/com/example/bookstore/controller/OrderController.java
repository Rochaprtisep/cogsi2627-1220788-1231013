package com.example.bookstore.controller;

import com.example.bookstore.model.*;
import com.example.bookstore.repository.*;
import com.example.bookstore.assembler.OrderModelAssembler;
import com.example.bookstore.metrics.BookstoreMetrics;
import org.springframework.hateoas.EntityModel;
import org.springframework.web.bind.annotation.*;

import java.util.List;

/**
 * Controller for managing Order resources.
 */
@RestController
@RequestMapping("/orders")
public class OrderController {

    private final OrderRepository repo;
    private final OrderModelAssembler assembler;
    private final BookstoreMetrics metrics;

    /**
     * Constructs an OrderController with the given repository, assembler and metrics.
     *
     * @param repo the OrderRepository for database operations
     * @param assembler the OrderModelAssembler for converting entities to models
     * @param metrics the application-specific metrics updated by the order operations
     */
    public OrderController(OrderRepository repo, OrderModelAssembler assembler, BookstoreMetrics metrics) {
        this.repo = repo;
        this.assembler = assembler;
        this.metrics = metrics;
    }

    /**
     * Retrieves all orders from the database.
     *
     * @return a list of all orders
     */
    @GetMapping
    public List<Order> all() {
        return repo.findAll();
    }

    /**
     * Retrieves a single order by its ID with HATEOAS links.
     *
     * @param id the order's unique identifier
     * @return an EntityModel containing the order and HATEOAS links
     * @throws RuntimeException if the order is not found
     */
    @GetMapping("/{id}")
    public EntityModel<Order> one(@PathVariable Long id) {
        return assembler.toModel(repo.findById(id).orElseThrow());
    }

    /**
     * Creates a new order in the database.
     *
     * @param o the order to create
     * @return the created order
     */
    @PostMapping
    public Order create(@RequestBody Order o) {
        Order saved = metrics.timeOrderProcessing(() -> repo.save(o));
        metrics.orderCreated();
        return saved;
    }

    /**
     * Marks an order as paid by updating its status.
     *
     * @param id the order's unique identifier
     * @return the updated order with PAID status
     * @throws RuntimeException if the order is not found
     */
    @PutMapping("/{id}/pay")
    public Order pay(@PathVariable Long id) {
        Order o = repo.findById(id).orElseThrow();
        o.setStatus(OrderStatus.PAID);
        Order saved = repo.save(o);
        metrics.orderPaid();
        return saved;
    }

    /**
     * Cancels an order by updating its status.
     *
     * @param id the order's unique identifier
     * @return the updated order with CANCELED status
     * @throws RuntimeException if the order is not found
     */
    @PutMapping("/{id}/cancel")
    public Order cancel(@PathVariable Long id) {
        Order o = repo.findById(id).orElseThrow();
        o.setStatus(OrderStatus.CANCELLED);
        Order saved = repo.save(o);
        metrics.orderCancelled();
        return saved;
    }
    
    /**
     * Deletes an order from the database.
     *
     * @param id the order's unique identifier
     */
    @DeleteMapping("/{id}")
    public void delete(@PathVariable Long id) {
        repo.deleteById(id);
    }
    
    
}